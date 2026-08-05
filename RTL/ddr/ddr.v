// ============================================================================
// Simplified SDRAM behavioral model
//
// Implements a functional SDRAM (PC100/PC133-style) model with:
//   * 4 banks (bank state, open-row tracking)
//   * ACTIVE / READ / WRITE / PRECHARGE / REFRESH / MRS commands
//   * Timing checks: tRCD (ACT->READ/WRITE), tRP (PRE->ACT), tRFC (REF->ACT)
//   * Programmable CAS latency and burst length (MRS)
//   * Byte-level write masking via DQM
//   * Burst read/write (output begins CAS_LATENCY cycles after READ)
//
// Note: this is a functional model for simulation/verification, not a
// synthesizable memory macro. Addresses are flat-mapped into a single
// reg array; reduce NUM_ROWS to speed up simulation. The rst_n port resets
// the model's internal state (a real SDRAM has no reset pin, it relies on
// the power-up sequence; the reset is provided for testbench convenience).
// ============================================================================
// verilator lint_off DECLFILENAME

module sdram_model #(
    parameter DQ_WIDTH       = 16,
    parameter A_WIDTH        = 13,   // row address bits (rows per bank)
    parameter BA_WIDTH       = 2,    // number of banks = 2^BA_WIDTH
    parameter COL_WIDTH      = 10,   // column address bits
    parameter NUM_ROWS       = 512,  // rows per bank (reduce for fast sim)
    parameter CAS_LATENCY    = 3,    // default CAS latency (cycles)
    parameter BURST_LENGTH   = 4,    // default burst length
    parameter tRCD_CYCLES    = 3,    // ACTIVE -> READ/WRITE
    parameter tRP_CYCLES     = 3,    // PRECHARGE -> ACTIVE
    parameter tRFC_CYCLES    = 10,   // REFRESH -> ACTIVE
    parameter MEM_INIT_FILE  = ""    // optional $readmemh init file
) (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               cke,
    input  wire               cs_n,
    input  wire               ras_n,
    input  wire               cas_n,
    input  wire               we_n,
    input  wire [A_WIDTH-1:0] addr,
    input  wire [BA_WIDTH-1:0] ba,
    input  wire [DQ_WIDTH/8-1:0] dqm,
    inout  wire [DQ_WIDTH-1:0] dq
);

    localparam NUM_BANKS = 1 << BA_WIDTH;
    localparam NUM_COLS  = 1 << COL_WIDTH;
    localparam MEM_DEPTH = NUM_BANKS * NUM_ROWS * NUM_COLS;
    localparam IDX_WIDTH = $clog2(MEM_DEPTH);

    // ------------------------------------------------------------------------
    // Command encoding: {RAS_n, CAS_n, WE_n}
    // ------------------------------------------------------------------------
    localparam [2:0] CMD_ACTIVE    = 3'b011,
                     CMD_READ      = 3'b101,
                     CMD_WRITE     = 3'b100,
                     CMD_PRECHARGE = 3'b010,
                     CMD_REFRESH   = 3'b001,
                     CMD_MRS       = 3'b000;

    localparam [1:0] ST_IDLE = 2'b00, ST_ACTIVE = 2'b01, ST_PRECHARGED = 2'b10;

    // ------------------------------------------------------------------------
    // Memory array
    // ------------------------------------------------------------------------
    reg [DQ_WIDTH-1:0] mem [0:MEM_DEPTH-1];

    integer init_i;
    initial begin
        for (init_i = 0; init_i < MEM_DEPTH; init_i = init_i + 1)
            mem[init_i] = {DQ_WIDTH{1'b0}};
        if (MEM_INIT_FILE != "")
            $readmemh(MEM_INIT_FILE, mem);
    end

    wire [2:0] cmd = {ras_n, cas_n, we_n};
    wire [COL_WIDTH-1:0] col = addr[COL_WIDTH-1:0];

    // ------------------------------------------------------------------------
    // Byte-level masked write into the memory array (nonblocking)
    // ------------------------------------------------------------------------
    task write_masked;
        input [BA_WIDTH-1:0]   t_ba;
        input [A_WIDTH-1:0]    t_row;
        input [COL_WIDTH-1:0]  t_col;
        input [DQ_WIDTH-1:0]   t_data;
        input [DQ_WIDTH/8-1:0] t_dqm;
        reg  [DQ_WIDTH-1:0]    t_tmp;
        integer                t_i;
        begin
            t_tmp = mem[IDX_WIDTH'({t_ba, t_row, t_col})];
            for (t_i = 0; t_i < DQ_WIDTH/8; t_i = t_i + 1) begin
                if (!t_dqm[t_i])
                    t_tmp[t_i*8 +: 8] = t_data[t_i*8 +: 8];
            end
            mem[IDX_WIDTH'({t_ba, t_row, t_col})] <= t_tmp;
        end
    endtask

    // ------------------------------------------------------------------------
    // Model state
    // ------------------------------------------------------------------------
    reg [63:0] cycle_cnt;
    reg [63:0] ref_cycle;
    reg [7:0]  cas_latency_reg;
    reg [7:0]  burst_len_reg;

    reg [1:0]         bank_state [NUM_BANKS];
    reg [A_WIDTH-1:0] open_row   [NUM_BANKS];
    reg [63:0]        act_cycle  [NUM_BANKS];
    reg [63:0]        pre_cycle  [NUM_BANKS];

    // Read datapath
    reg [DQ_WIDTH-1:0]  dq_out;
    reg                 dq_oe;
    reg                 rd_pending;
    reg [7:0]           rd_timer;
    reg [COL_WIDTH-1:0] rd_col;
    reg [BA_WIDTH-1:0]  rd_ba;
    reg [A_WIDTH-1:0]   rd_row;
    reg [7:0]           rd_burst_cnt;

    // Write datapath
    reg                 wr_active;
    reg [COL_WIDTH-1:0] wr_col;
    reg [BA_WIDTH-1:0]  wr_ba;
    reg [A_WIDTH-1:0]   wr_row;
    reg [7:0]           wr_burst_cnt;

    // ------------------------------------------------------------------------
    // Main behavior: commands + read/write bursts in one process so the
    // memory array and datapath state have exactly one driver.
    // ------------------------------------------------------------------------
    integer b, p;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cycle_cnt       <= 64'h0;
            ref_cycle       <= 64'h0;
            cas_latency_reg <= CAS_LATENCY;
            burst_len_reg   <= BURST_LENGTH;
            dq_out          <= {DQ_WIDTH{1'b0}};
            dq_oe           <= 1'b0;
            rd_pending      <= 1'b0;
            rd_timer        <= 8'h0;
            rd_col          <= {COL_WIDTH{1'b0}};
            rd_ba           <= {BA_WIDTH{1'b0}};
            rd_row          <= {A_WIDTH{1'b0}};
            rd_burst_cnt    <= 8'h0;
            wr_active       <= 1'b0;
            wr_col          <= {COL_WIDTH{1'b0}};
            wr_ba           <= {BA_WIDTH{1'b0}};
            wr_row          <= {A_WIDTH{1'b0}};
            wr_burst_cnt    <= 8'h0;
            for (b = 0; b < NUM_BANKS; b = b + 1) begin
                bank_state[b] <= ST_IDLE;
                open_row[b]   <= {A_WIDTH{1'b0}};
                act_cycle[b]  <= 64'h0;
                pre_cycle[b]  <= 64'h0;
            end
        end else if (cke) begin
            cycle_cnt <= cycle_cnt + 1;

            // --- read burst datapath ---------------------------------------
            if (rd_pending) begin
                if (rd_timer > 0) begin
                    rd_timer <= rd_timer - 1;
                end else begin
                    dq_out <= mem[IDX_WIDTH'({rd_ba, rd_row, rd_col})];
                    dq_oe  <= 1'b1;
                    rd_col <= rd_col + 1'b1;
                    if (rd_burst_cnt <= 1) begin
                        rd_pending <= 1'b0;
                        dq_oe      <= 1'b0;
                    end
                    rd_burst_cnt <= rd_burst_cnt - 1;
                end
            end else begin
                dq_oe <= 1'b0;
            end

            // --- write burst datapath --------------------------------------
            if (wr_active) begin
                if (wr_burst_cnt > 0) begin
                    write_masked(wr_ba, wr_row, wr_col, dq, dqm);
                    wr_col <= wr_col + 1'b1;
                    wr_burst_cnt <= wr_burst_cnt - 1;
                end else begin
                    wr_active <= 1'b0;
                end
            end

            // --- command decoder -------------------------------------------
            if (!cs_n) begin
                case (cmd)
                    CMD_ACTIVE: begin
                        if ((cycle_cnt >= pre_cycle[ba] + tRP_CYCLES) &&
                            (cycle_cnt >= ref_cycle  + tRFC_CYCLES)) begin
                            open_row[ba]   <= addr;
                            bank_state[ba] <= ST_ACTIVE;
                            act_cycle[ba]  <= cycle_cnt;
                        end
                    end

                    CMD_READ: begin
                        if ((bank_state[ba] == ST_ACTIVE) &&
                            (cycle_cnt >= act_cycle[ba] + tRCD_CYCLES) &&
                            !rd_pending) begin
                            rd_pending   <= 1'b1;
                            rd_timer     <= cas_latency_reg;
                            rd_col       <= col;
                            rd_ba        <= ba;
                            rd_row       <= open_row[ba];
                            rd_burst_cnt <= burst_len_reg;
                            dq_oe        <= 1'b0;
                        end
                    end

                    CMD_WRITE: begin
                        if ((bank_state[ba] == ST_ACTIVE) &&
                            (cycle_cnt >= act_cycle[ba] + tRCD_CYCLES) &&
                            !wr_active) begin
                            write_masked(ba, open_row[ba], col, dq, dqm);
                            wr_active    <= 1'b1;
                            wr_col       <= col + 1'b1;
                            wr_ba        <= ba;
                            wr_row       <= open_row[ba];
                            wr_burst_cnt <= burst_len_reg - 1;
                        end
                    end

                    CMD_PRECHARGE: begin
                        if (addr[A_WIDTH-1]) begin          // A10 = 1: all banks
                            for (p = 0; p < NUM_BANKS; p = p + 1) begin
                                pre_cycle[p]  <= cycle_cnt;
                                bank_state[p] <= ST_PRECHARGED;
                            end
                        end else begin
                            pre_cycle[ba]  <= cycle_cnt;
                            bank_state[ba] <= ST_PRECHARGED;
                        end
                    end

                    CMD_REFRESH: begin
                        ref_cycle <= cycle_cnt;
                    end

                    CMD_MRS: begin
                        case (addr[2:0])
                            3'b000: burst_len_reg <= 8'd1;
                            3'b001: burst_len_reg <= 8'd2;
                            3'b010: burst_len_reg <= 8'd4;
                            3'b011: burst_len_reg <= 8'd8;
                            default: burst_len_reg <= 8'd4;
                        endcase
                        case (addr[6:4])
                            3'b001: cas_latency_reg <= 8'd1;
                            3'b010: cas_latency_reg <= 8'd2;
                            3'b011: cas_latency_reg <= 8'd3;
                            3'b100: cas_latency_reg <= 8'd4;
                            3'b101: cas_latency_reg <= 8'd5;
                            3'b110: cas_latency_reg <= 8'd6;
                            3'b111: cas_latency_reg <= 8'd7;
                            default: cas_latency_reg <= 8'd2;
                        endcase
                    end

                    default: ;                             // NOP / DESELECT
                endcase
            end
        end
    end

    // ------------------------------------------------------------------------
    // Data bus output (tri-state)
    // ------------------------------------------------------------------------
    assign dq = dq_oe ? dq_out : {DQ_WIDTH{1'bz}};

endmodule

