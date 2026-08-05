// ============================================================================
// Crossbar NoC: NUM_MASTERS masters x NUM_SLAVES slaves
//
// Protocol (request channel, master -> crossbar -> slave):
//   req_valid  : master has a request
//   req_write  : 1 = write, 0 = read
//   req_addr   : target address (also selects the destination slave)
//   req_wdata  : write data
//   req_ready  : high when the request is accepted (valid && ready)
//
// Protocol (response channel, slave -> crossbar -> master):
//   resp_valid : slave returns a response
//   resp_rdata : read data
//   resp_ready : high when the master consumes the response
//
// Address map: each slave owns a contiguous region of 2^SLAVE_REGION_BITS
// bytes. Slave i occupies base address i * 2^SLAVE_REGION_BITS.
//
// Characteristics:
//   * Round-robin arbitration, independent per slave port.
//   * One outstanding transaction per slave port: after a request is accepted
//     the port is "busy" until the response is consumed by the master, so
//     response routing can never be corrupted.
//   * A master must issue only one request at a time (its response port is
//     shared), i.e. it cannot target two different slaves simultaneously.
// ============================================================================
// verilator lint_off DECLFILENAME

module noc_crossbar #(
    parameter NUM_MASTERS       = 2,
    parameter NUM_SLAVES        = 4,
    parameter ADDR_WIDTH        = 32,
    parameter DATA_WIDTH        = 32,
    parameter SLAVE_REGION_BITS = 12        // 2^12 = 4 KB per slave
) (
    input  wire clk,
    input  wire rst_n,

    // Master request interfaces (inputs to the crossbar)
    input  wire [NUM_MASTERS-1:0]                 m_req_valid,
    input  wire [NUM_MASTERS-1:0]                 m_req_write,
    input  wire [NUM_MASTERS*ADDR_WIDTH-1:0]      m_req_addr,
    input  wire [NUM_MASTERS*DATA_WIDTH-1:0]      m_req_wdata,
    output reg  [NUM_MASTERS-1:0]                 m_req_ready,

    // Master response interfaces (outputs of the crossbar)
    output reg  [NUM_MASTERS-1:0]                 m_resp_valid,
    output wire [NUM_MASTERS*DATA_WIDTH-1:0]      m_resp_rdata,
    input  wire [NUM_MASTERS-1:0]                 m_resp_ready,

    // Slave request interfaces (outputs of the crossbar)
    output reg  [NUM_SLAVES-1:0]                  s_req_valid,
    output reg  [NUM_SLAVES-1:0]                  s_req_write,
    output wire [NUM_SLAVES*ADDR_WIDTH-1:0]       s_req_addr,
    output wire [NUM_SLAVES*DATA_WIDTH-1:0]       s_req_wdata,
    input  wire [NUM_SLAVES-1:0]                  s_req_ready,

    // Slave response interfaces (inputs to the crossbar)
    input  wire [NUM_SLAVES-1:0]                  s_resp_valid,
    input  wire [NUM_SLAVES*DATA_WIDTH-1:0]       s_resp_rdata,
    output reg  [NUM_SLAVES-1:0]                  s_resp_ready
);

    localparam SLAVE_ID_BITS  = (NUM_SLAVES  > 1) ? $clog2(NUM_SLAVES)  : 1;
    localparam MASTER_ID_BITS = (NUM_MASTERS > 1) ? $clog2(NUM_MASTERS) : 1;

    // ------------------------------------------------------------------------
    // Flattened buses <-> unpacked arrays
    // ------------------------------------------------------------------------
    wire [ADDR_WIDTH-1:0]  m_req_addr_a  [NUM_MASTERS];
    wire [DATA_WIDTH-1:0]  m_req_wdata_a [NUM_MASTERS];
    reg  [DATA_WIDTH-1:0]  m_resp_rdata_a[NUM_MASTERS];
    reg  [ADDR_WIDTH-1:0]  s_req_addr_a  [NUM_SLAVES];
    reg  [DATA_WIDTH-1:0]  s_req_wdata_a [NUM_SLAVES];
    wire [DATA_WIDTH-1:0]  s_resp_rdata_a[NUM_SLAVES];

    genvar g;
    generate
        for (g = 0; g < NUM_MASTERS; g = g + 1) begin : g_master_map
            assign m_req_addr_a[g]  = m_req_addr[g*ADDR_WIDTH +: ADDR_WIDTH];
            assign m_req_wdata_a[g] = m_req_wdata[g*DATA_WIDTH +: DATA_WIDTH];
            assign m_resp_rdata[g*DATA_WIDTH +: DATA_WIDTH] = m_resp_rdata_a[g];
        end
        for (g = 0; g < NUM_SLAVES; g = g + 1) begin : g_slave_map
            assign s_req_addr[g*ADDR_WIDTH +: ADDR_WIDTH]  = s_req_addr_a[g];
            assign s_req_wdata[g*DATA_WIDTH +: DATA_WIDTH] = s_req_wdata_a[g];
            assign s_resp_rdata_a[g] = s_resp_rdata[g*DATA_WIDTH +: DATA_WIDTH];
        end
    endgenerate

    // ------------------------------------------------------------------------
    // Address decode: which slave does each master request target?
    // ------------------------------------------------------------------------
    reg [SLAVE_ID_BITS-1:0] target [NUM_MASTERS];
    integer td;
    always_comb begin
        for (td = 0; td < NUM_MASTERS; td = td + 1) begin
            if (SLAVE_REGION_BITS + SLAVE_ID_BITS <= ADDR_WIDTH)
                target[td] = m_req_addr_a[td][SLAVE_REGION_BITS +: SLAVE_ID_BITS];
            else
                target[td] = {SLAVE_ID_BITS{1'b0}};
        end
    end

    wire [NUM_MASTERS-1:0] req_for_slave [NUM_SLAVES];
    genvar h;
    generate
        for (g = 0; g < NUM_SLAVES; g = g + 1) begin : g_decode
            for (h = 0; h < NUM_MASTERS; h = h + 1) begin : g_decode_master
                assign req_for_slave[g][h] =
                    m_req_valid[h] && (target[h] == SLAVE_ID_BITS'(g));
            end
        end
    endgenerate

    // ------------------------------------------------------------------------
    // Per-slave state
    // ------------------------------------------------------------------------
    reg [MASTER_ID_BITS-1:0] grant_master [NUM_SLAVES];  // which master owns this port
    reg [MASTER_ID_BITS-1:0] rr_ptr       [NUM_SLAVES];  // round-robin pointer
    reg                      busy         [NUM_SLAVES];  // transaction in flight

    // Round-robin arbitration, computed combinationally for every cycle
    reg [MASTER_ID_BITS-1:0] grant_actual [NUM_SLAVES];
    reg                      grant_found [NUM_SLAVES];
    integer ar_i, ar_m;
    reg [MASTER_ID_BITS-1:0] ar_rot;
    always_comb begin
        for (ar_i = 0; ar_i < NUM_SLAVES; ar_i = ar_i + 1) begin
            grant_actual[ar_i] = {MASTER_ID_BITS{1'b0}};
            grant_found[ar_i]  = 1'b0;
            for (ar_m = 0; ar_m < NUM_MASTERS; ar_m = ar_m + 1) begin
                ar_rot = MASTER_ID_BITS'((ar_m + rr_ptr[ar_i]) % NUM_MASTERS);
                if (!grant_found[ar_i] && req_for_slave[ar_i][ar_rot]) begin
                    grant_actual[ar_i] = ar_rot;
                    grant_found[ar_i]  = 1'b1;
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // Request forwarding (combinational)
    // ------------------------------------------------------------------------
    integer rf_i, rf_k;
    always_comb begin
        for (rf_i = 0; rf_i < NUM_SLAVES; rf_i = rf_i + 1) begin
            if (grant_found[rf_i] && !busy[rf_i]) begin
                s_req_valid[rf_i]   = 1'b1;
                s_req_write[rf_i]   = m_req_write[grant_actual[rf_i]];
                s_req_addr_a[rf_i]  = m_req_addr_a[grant_actual[rf_i]];
                s_req_wdata_a[rf_i] = m_req_wdata_a[grant_actual[rf_i]];
            end else begin
                s_req_valid[rf_i]   = 1'b0;
                s_req_write[rf_i]   = 1'b0;
                s_req_addr_a[rf_i]  = {ADDR_WIDTH{1'b0}};
                s_req_wdata_a[rf_i] = {DATA_WIDTH{1'b0}};
            end
        end
        for (rf_k = 0; rf_k < NUM_MASTERS; rf_k = rf_k + 1) begin
            m_req_ready[rf_k] = 1'b0;
        end
        for (rf_i = 0; rf_i < NUM_SLAVES; rf_i = rf_i + 1) begin
            if (grant_found[rf_i] && !busy[rf_i])
                m_req_ready[grant_actual[rf_i]] = s_req_ready[rf_i];
        end
    end

    // ------------------------------------------------------------------------
    // Response forwarding (combinational)
    // ------------------------------------------------------------------------
    integer rp_i, rp_k;
    always_comb begin
        for (rp_i = 0; rp_i < NUM_SLAVES; rp_i = rp_i + 1) begin
            s_resp_ready[rp_i] = busy[rp_i] ? m_resp_ready[grant_master[rp_i]] : 1'b0;
        end
        for (rp_k = 0; rp_k < NUM_MASTERS; rp_k = rp_k + 1) begin
            m_resp_valid[rp_k]   = 1'b0;
            m_resp_rdata_a[rp_k] = {DATA_WIDTH{1'b0}};
        end
        for (rp_i = 0; rp_i < NUM_SLAVES; rp_i = rp_i + 1) begin
            if (busy[rp_i]) begin
                m_resp_valid[grant_master[rp_i]]   = s_resp_valid[rp_i];
                m_resp_rdata_a[grant_master[rp_i]] = s_resp_rdata_a[rp_i];
            end
        end
    end

    // ------------------------------------------------------------------------
    // Sequential state update
    // ------------------------------------------------------------------------
    integer sq_i;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (sq_i = 0; sq_i < NUM_SLAVES; sq_i = sq_i + 1) begin
                busy[sq_i]         <= 1'b0;
                grant_master[sq_i] <= {MASTER_ID_BITS{1'b0}};
                rr_ptr[sq_i]       <= {MASTER_ID_BITS{1'b0}};
            end
        end else begin
            for (sq_i = 0; sq_i < NUM_SLAVES; sq_i = sq_i + 1) begin
                if (busy[sq_i]) begin
                    // Port is released once the master consumes the response
                    if (s_resp_valid[sq_i] && s_resp_ready[sq_i])
                        busy[sq_i] <= 1'b0;
                end else if (s_req_valid[sq_i] && s_req_ready[sq_i]) begin
                    // Request accepted: record owner and advance the arbiter
                    busy[sq_i]         <= 1'b1;
                    grant_master[sq_i] <= grant_actual[sq_i];
                    rr_ptr[sq_i] <= MASTER_ID_BITS'((grant_actual[sq_i] + 1) % NUM_MASTERS);
                end
            end
        end
    end

endmodule

