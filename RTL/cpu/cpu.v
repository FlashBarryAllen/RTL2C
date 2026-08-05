// ============================================================================
// Single-cycle RISC-V (RV32I subset) processor core
//
// Supported instructions:
//   R-type : add, sub, and, or, xor, slt, sll, srl, sra
//   I-type : addi, andi, ori, xori, slti, slli, srli, srai
//   Load   : lw
//   Store  : sw
//   Branch : beq, bne, blt, bge
//   Jump   : jal, jalr
//   Upper  : lui, auipc
//
// Single-cycle datapath: fetch/decode/execute/memory/writeback all happen in
// one clock period. Harvard-style (separate) instruction/data memories with
// synchronous writes and asynchronous reads. Both memories are word-aligned
// and can be initialized via $readmemh.
// ============================================================================
// verilator lint_off DECLFILENAME

module riscv_core #(
    parameter RESET_VECTOR   = 32'h0000_0000,
    parameter IMEM_WORDS     = 1024,   // number of words, must be power of two
    parameter DMEM_WORDS     = 1024,   // number of words, must be power of two
    parameter IMEM_INIT_FILE = "",     // optional hex file for instruction memory
    parameter DMEM_INIT_FILE = ""      // optional hex file for data memory
) (
    input  wire        clk,
    input  wire        rst_n,
    output wire [31:0] pc_o,
    output wire [31:0] inst_o,
    output wire [31:0] dmem_addr_o,
    output wire [31:0] dmem_wdata_o,
    output wire        dmem_wen_o
);
    // ------------------------------------------------------------------------
    // Instruction fetch stage
    // ------------------------------------------------------------------------
    reg  [31:0] pc;
    wire [31:0] inst = imem[pc[31:2] & (IMEM_WORDS - 1)];

    // ------------------------------------------------------------------------
    // Instruction decode stage
    // ------------------------------------------------------------------------
    wire [6:0]  opcode = inst[6:0];
    wire [4:0]  rd     = inst[11:7];
    wire [2:0]  funct3 = inst[14:12];
    wire [4:0]  rs1    = inst[19:15];
    wire [4:0]  rs2    = inst[24:20];
    wire        funct7_5 = inst[30];     // funct7[5]: selects SUB/SRA vs ADD/SRL

    // Register file
    reg  [31:0] regfile [0:31];
    wire [31:0] rd1 = regfile[rs1];
    wire [31:0] rd2 = regfile[rs2];

    // Immediate generation
    reg  [31:0] imm_ext;
    always_comb begin
        case (opcode)
            7'b0010011, 7'b0000011, 7'b1100111:  // I-type
                imm_ext = {{20{inst[31]}}, inst[31:20]};
            7'b0100011:                          // S-type
                imm_ext = {{20{inst[31]}}, inst[31:25], inst[11:7]};
            7'b1100011:                          // B-type
                imm_ext = {{19{inst[31]}}, inst[31], inst[7], inst[30:25], inst[11:8], 1'b0};
            7'b1101111:                          // J-type
                imm_ext = {{11{inst[31]}}, inst[31], inst[19:12], inst[20], inst[30:21], 1'b0};
            7'b0110111, 7'b0010111:              // U-type
                imm_ext = {inst[31:12], 12'b0};
            default:
                imm_ext = 32'h0;
        endcase
    end

    // ------------------------------------------------------------------------
    // Control unit
    // ------------------------------------------------------------------------
    reg        reg_write;
    reg        mem_write;
    reg        mem_to_reg;
    reg        branch;
    reg        jump;
    reg  [1:0] alu_src_a;   // 00: rs1, 01: pc, 10: zero
    reg  [1:0] alu_src_b;   // 00: rs2, 01: immediate

    always_comb begin
        reg_write  = 1'b0;
        mem_write  = 1'b0;
        mem_to_reg = 1'b0;
        branch     = 1'b0;
        jump       = 1'b0;
        alu_src_a  = 2'b00;
        alu_src_b  = 2'b00;
        case (opcode)
            7'b0110011: begin                       // R-type
                reg_write = 1'b1;
                alu_src_a = 2'b00;
                alu_src_b = 2'b00;
            end
            7'b0010011: begin                       // I-type ALU
                reg_write = 1'b1;
                alu_src_a = 2'b00;
                alu_src_b = 2'b01;
            end
            7'b0000011: begin                       // Load
                reg_write  = 1'b1;
                mem_to_reg = 1'b1;
                alu_src_a  = 2'b00;
                alu_src_b  = 2'b01;
            end
            7'b0100011: begin                       // Store
                mem_write = 1'b1;
                alu_src_a = 2'b00;
                alu_src_b = 2'b01;
            end
            7'b1100011: begin                       // Branch
                branch    = 1'b1;
                alu_src_a = 2'b00;
                alu_src_b = 2'b00;
            end
            7'b1101111: begin                       // JAL
                reg_write = 1'b1;
                jump      = 1'b1;
                alu_src_a = 2'b01;
                alu_src_b = 2'b01;
            end
            7'b1100111: begin                       // JALR
                reg_write = 1'b1;
                jump      = 1'b1;
                alu_src_a = 2'b00;
                alu_src_b = 2'b01;
            end
            7'b0110111: begin                       // LUI
                reg_write = 1'b1;
                alu_src_a = 2'b10;
                alu_src_b = 2'b01;
            end
            7'b0010111: begin                       // AUIPC
                reg_write = 1'b1;
                alu_src_a = 2'b01;
                alu_src_b = 2'b01;
            end
            default: begin
            end
        endcase
    end

    // ------------------------------------------------------------------------
    // ALU control
    // ------------------------------------------------------------------------
    localparam [3:0] ALU_ADD = 4'b0000,
                     ALU_SUB = 4'b0001,
                     ALU_AND = 4'b0010,
                     ALU_OR  = 4'b0011,
                     ALU_XOR = 4'b0100,
                     ALU_SLT = 4'b0101,
                     ALU_SLL = 4'b0110,
                     ALU_SRL = 4'b0111,
                     ALU_SRA = 4'b1000;

    reg  [3:0] alu_ctrl;
    always_comb begin
        alu_ctrl = ALU_ADD;
        case (opcode)
            7'b0110011: begin                       // R-type
                case (funct3)
                    3'b000: alu_ctrl = funct7_5 ? ALU_SUB : ALU_ADD;
                    3'b001: alu_ctrl = ALU_SLL;
                    3'b010: alu_ctrl = ALU_SLT;
                    3'b100: alu_ctrl = ALU_XOR;
                    3'b101: alu_ctrl = funct7_5 ? ALU_SRA : ALU_SRL;
                    3'b110: alu_ctrl = ALU_OR;
                    3'b111: alu_ctrl = ALU_AND;
                    default: alu_ctrl = ALU_ADD;
                endcase
            end
            7'b0010011: begin                       // I-type ALU
                case (funct3)
                    3'b000: alu_ctrl = ALU_ADD;
                    3'b001: alu_ctrl = ALU_SLL;
                    3'b010: alu_ctrl = ALU_SLT;
                    3'b100: alu_ctrl = ALU_XOR;
                    3'b101: alu_ctrl = funct7_5 ? ALU_SRA : ALU_SRL;
                    3'b110: alu_ctrl = ALU_OR;
                    3'b111: alu_ctrl = ALU_AND;
                    default: alu_ctrl = ALU_ADD;
                endcase
            end
            7'b1100011: begin                       // Branch (comparison)
                case (funct3)
                    3'b000, 3'b001: alu_ctrl = ALU_SUB;   // BEQ/BNE
                    3'b100, 3'b101: alu_ctrl = ALU_SLT;   // BLT/BGE
                    default: alu_ctrl = ALU_SUB;
                endcase
            end
            default: begin                          // ADD for all others
                alu_ctrl = ALU_ADD;
            end
        endcase
    end

    // ------------------------------------------------------------------------
    // Execute stage
    // ------------------------------------------------------------------------
    wire [31:0] alu_a = (alu_src_a == 2'b00) ? rd1 :
                        (alu_src_a == 2'b01) ? pc  : 32'b0;
    wire [31:0] alu_b = (alu_src_b == 2'b00) ? rd2 : imm_ext;

    reg  [31:0] alu_result;
    always_comb begin
        case (alu_ctrl)
            ALU_ADD: alu_result = alu_a + alu_b;
            ALU_SUB: alu_result = alu_a - alu_b;
            ALU_AND: alu_result = alu_a & alu_b;
            ALU_OR : alu_result = alu_a | alu_b;
            ALU_XOR: alu_result = alu_a ^ alu_b;
            ALU_SLT: alu_result = ($signed(alu_a) < $signed(alu_b)) ? 32'b1 : 32'b0;
            ALU_SLL: alu_result = alu_a << alu_b[4:0];
            ALU_SRL: alu_result = alu_a >> alu_b[4:0];
            ALU_SRA: alu_result = $signed($signed(alu_a) >>> alu_b[4:0]);
            default: alu_result = 32'b0;
        endcase
    end

    reg branch_taken;
    always_comb begin
        branch_taken = 1'b0;
        if (branch) begin
            case (funct3)
                3'b000: branch_taken = (alu_result == 32'b0);  // BEQ
                3'b001: branch_taken = (alu_result != 32'b0);  // BNE
                3'b100: branch_taken = (alu_result == 32'b1);  // BLT
                3'b101: branch_taken = (alu_result == 32'b0);  // BGE
                default: branch_taken = 1'b0;
            endcase
        end
    end

    // ------------------------------------------------------------------------
    // Memory stage (data memory)
    // ------------------------------------------------------------------------
    reg  [31:0] dmem [0:DMEM_WORDS - 1];
    wire [31:0] dmem_rdata = dmem[alu_result[31:2] & (DMEM_WORDS - 1)];

    always_ff @(posedge clk) begin
        if (mem_write)
            dmem[alu_result[31:2] & (DMEM_WORDS - 1)] <= rd2;
    end

    // ------------------------------------------------------------------------
    // Writeback stage
    // ------------------------------------------------------------------------
    wire [31:0] wb_data = mem_to_reg ? dmem_rdata : alu_result;

    always_ff @(posedge clk) begin
        if (reg_write && (rd != 5'b0))
            regfile[rd] <= wb_data;
    end

    // ------------------------------------------------------------------------
    // Program counter
    // ------------------------------------------------------------------------
    reg  [31:0] pc_next;
    always_comb begin
        if (jump)                    pc_next = alu_result & ~32'h1;  // JAL / JALR
        else if (branch_taken)       pc_next = pc + imm_ext;         // branch taken
        else                         pc_next = pc + 32'h4;           // sequential
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) pc <= RESET_VECTOR;
        else        pc <= pc_next;
    end

    // ------------------------------------------------------------------------
    // Instruction memory
    // ------------------------------------------------------------------------
    reg [31:0] imem [0:IMEM_WORDS - 1];

    initial begin
        if (IMEM_INIT_FILE != "") $readmemh(IMEM_INIT_FILE, imem);
        if (DMEM_INIT_FILE != "") $readmemh(DMEM_INIT_FILE, dmem);
    end

    // ------------------------------------------------------------------------
    // Debug / observation outputs
    // ------------------------------------------------------------------------
    assign pc_o        = pc;
    assign inst_o      = inst;
    assign dmem_addr_o = alu_result;
    assign dmem_wdata_o = rd2;
    assign dmem_wen_o  = mem_write;

endmodule
