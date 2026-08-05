// Small integration top used to compare Verilator's flat and hierarchical
// compilation modes.  The CPU's existing store-observation port is used as a
// NoC master; the NoC routes it to an SDRAM command adapter and SDRAM model.
module soc_top (
    input  wire        clk,
    input  wire        rst_n,
    output wire [31:0] cpu_pc_o,
    output wire        noc_store_accepted_o
);
    wire [31:0] cpu_pc;
    wire [31:0] cpu_inst;
    wire [31:0] cpu_dmem_addr;
    wire [31:0] cpu_dmem_wdata;
    wire        cpu_dmem_wen;

    riscv_core u_cpu (
        .clk(clk), .rst_n(rst_n), .pc_o(cpu_pc), .inst_o(cpu_inst),
        .dmem_addr_o(cpu_dmem_addr), .dmem_wdata_o(cpu_dmem_wdata),
        .dmem_wen_o(cpu_dmem_wen)
    );

    wire        m_req_ready, m_resp_valid;
    wire [31:0] m_resp_rdata;
    wire        s_req_valid, s_req_write, s_req_ready;
    wire [31:0] s_req_addr, s_req_wdata, s_resp_rdata;
    wire        s_resp_valid, s_resp_ready;

    noc_crossbar #(.NUM_MASTERS(1), .NUM_SLAVES(1)) u_noc (
        .clk(clk), .rst_n(rst_n),
        .m_req_valid(cpu_dmem_wen), .m_req_write(1'b1),
        .m_req_addr(cpu_dmem_addr), .m_req_wdata(cpu_dmem_wdata),
        .m_req_ready(m_req_ready), .m_resp_valid(m_resp_valid),
        .m_resp_rdata(m_resp_rdata), .m_resp_ready(1'b1),
        .s_req_valid(s_req_valid), .s_req_write(s_req_write),
        .s_req_addr(s_req_addr), .s_req_wdata(s_req_wdata),
        .s_req_ready(s_req_ready), .s_resp_valid(s_resp_valid),
        .s_resp_rdata(s_resp_rdata), .s_resp_ready(s_resp_ready)
    );

    wire        dram_cke, dram_cs_n, dram_ras_n, dram_cas_n, dram_we_n;
    wire [12:0] dram_addr;
    wire [1:0]  dram_ba;
    wire [1:0]  dram_dqm;
    wire [15:0] dram_dq;

    noc_sdram_adapter u_sdram_adapter (
        .clk(clk), .rst_n(rst_n),
        .req_valid(s_req_valid), .req_write(s_req_write),
        .req_addr(s_req_addr), .req_wdata(s_req_wdata), .req_ready(s_req_ready),
        .resp_valid(s_resp_valid), .resp_rdata(s_resp_rdata), .resp_ready(s_resp_ready),
        .cke(dram_cke), .cs_n(dram_cs_n), .ras_n(dram_ras_n), .cas_n(dram_cas_n),
        .we_n(dram_we_n), .addr(dram_addr), .ba(dram_ba), .dqm(dram_dqm), .dq(dram_dq)
    );

    sdram_model #(.NUM_ROWS(8), .COL_WIDTH(6), .BURST_LENGTH(1)) u_ddr (
        .clk(clk), .rst_n(rst_n), .cke(dram_cke), .cs_n(dram_cs_n),
        .ras_n(dram_ras_n), .cas_n(dram_cas_n), .we_n(dram_we_n),
        .addr(dram_addr), .ba(dram_ba), .dqm(dram_dqm), .dq(dram_dq)
    );

    assign cpu_pc_o = cpu_pc;
    assign noc_store_accepted_o = cpu_dmem_wen && m_req_ready;
endmodule

// Converts one NoC write transaction into ACTIVE, tRCD wait, and WRITE SDRAM
// commands.  A response is generated after the command is accepted so the
// crossbar can release its outstanding-transaction slot.
module noc_sdram_adapter (
    input wire clk, input wire rst_n,
    input wire req_valid, input wire req_write, input wire [31:0] req_addr,
    input wire [31:0] req_wdata, output wire req_ready,
    output wire resp_valid, output wire [31:0] resp_rdata, input wire resp_ready,
    output wire cke, output reg cs_n, output reg ras_n, output reg cas_n,
    output reg we_n, output reg [12:0] addr, output reg [1:0] ba,
    output wire [1:0] dqm, inout wire [15:0] dq
);
    localparam ST_INIT = 3'd0, ST_IDLE = 3'd1, ST_ACT = 3'd2,
               ST_RCD = 3'd3, ST_WRITE = 3'd4, ST_RESP = 3'd5;
    reg [2:0] state;
    reg [3:0] wait_count;
    reg [31:0] saved_addr, saved_wdata;

    assign cke = 1'b1;
    assign dqm = 2'b00;
    assign req_ready = (state == ST_IDLE);
    assign resp_valid = (state == ST_RESP);
    assign resp_rdata = 32'b0;
    assign dq = (state == ST_WRITE) ? saved_wdata[15:0] : 16'bz;

    always_comb begin
        cs_n = 1'b1; ras_n = 1'b1; cas_n = 1'b1; we_n = 1'b1;
        addr = saved_addr[18:6];
        ba = saved_addr[20:19];
        if (state == ST_ACT) begin
            cs_n = 1'b0; ras_n = 1'b0; cas_n = 1'b1; we_n = 1'b1;
        end else if (state == ST_WRITE) begin
            cs_n = 1'b0; ras_n = 1'b1; cas_n = 1'b0; we_n = 1'b0;
            addr = {7'b0, saved_addr[5:0]};
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= ST_INIT;
            wait_count <= 4'd0;
            saved_addr <= 32'b0;
            saved_wdata <= 32'b0;
        end else begin
            case (state)
                // Match the SDRAM model's initial tRFC guard (10 cycles).
                ST_INIT: if (wait_count == 4'd10) state <= ST_IDLE;
                         else wait_count <= wait_count + 1'b1;
                ST_IDLE: if (req_valid && req_ready && req_write) begin
                    saved_addr <= req_addr;
                    saved_wdata <= req_wdata;
                    state <= ST_ACT;
                end
                ST_ACT: begin state <= ST_RCD; wait_count <= 4'd0; end
                ST_RCD: if (wait_count == 4'd3) state <= ST_WRITE;
                        else wait_count <= wait_count + 1'b1;
                ST_WRITE: state <= ST_RESP;
                ST_RESP: if (resp_ready) state <= ST_IDLE;
                default: state <= ST_INIT;
            endcase
        end
    end
endmodule

