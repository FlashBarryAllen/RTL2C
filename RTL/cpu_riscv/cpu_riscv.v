// =================================================================
// 完整的 RV32I 最简单核 CPU 系统 RTL
// 支持指令: ADD, SUB, AND, OR, LW, SW, BEQ, JAL
// =================================================================

module cpu_top (
    input  wire        clk,
    input  wire        rst_n,
    output reg  [7:0]  o_led     // 外设：输出到 LED
);

    // -------------------------------------------------------------
    // 1. 程序计数器 (PC) 与 取指阶段 (Fetch)
    // -------------------------------------------------------------
    reg  [31:0] pc;
    wire [31:0] next_pc;
    wire [31:0] instr;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) pc <= 32'h0000_0000;
        else        pc <= next_pc;
    end

    // -------------------------------------------------------------
    // 2. 译码阶段 (Decode) & 寄存器堆 (Register File)
    // -------------------------------------------------------------
    wire [4:0]  rs1      = instr[19:15];
    wire [4:0]  rs2      = instr[24:20];
    wire [4:0]  rd       = instr[11:7];
    wire [6:0]  opcode   = instr[6:0];
    wire [2:0]  funct3   = instr[14:12];
    wire [6:0]  funct7   = instr[31:25];

    // 立即数解码 (I-type, S-type, B-type, J-type)
    wire [31:0] imm_i    = {{20{instr[31]}}, instr[31:20]};
    wire [31:0] imm_s    = {{20{instr[31]}}, instr[31:25], instr[11:7]};
    wire [31:0] imm_b    = {{20{instr[31]}}, instr[7], instr[30:25], instr[11:8], 1'b0};
    wire [31:0] imm_j    = {{12{instr[31]}}, instr[19:12], instr[20], instr[30:21], 1'b0};

    // 控制信号
    wire is_alu_reg  = (opcode == 7'h33); // R-type (ADD/SUB/AND/OR)
    wire is_alu_imm  = (opcode == 7'h13); // I-type alu (ADDI)
    wire is_load     = (opcode == 7'h03); // LW
    wire is_store    = (opcode == 7'h23); // SW
    wire is_beq      = (opcode == 7'h63); // BEQ
    wire shift_right = (opcode == 7'h6f); // JAL

    // 寄存器堆
    reg [31:0] regs [0:31];
    wire [31:0] reg_data1 = (rs1 == 5'b0) ? 32'b0 : regs[rs1];
    wire [31:0] reg_data2 = (rs2 == 5'b0) ? 32'b0 : regs[rs2];
    
    wire [31:0] reg_write_data;
    wire        reg_write_en = (is_alu_reg || is_alu_imm || is_load || shift_right);

    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i < 32; i = i + 1) regs[i] <= 32'b0;
        end else if (reg_write_en && (rd != 5'b0)) begin
            regs[rd] <= reg_write_data;
        end
    end

    // -------------------------------------------------------------
    // 3. 执行阶段 (Execute / ALU)
    // -------------------------------------------------------------
    // 【核心修复】SW指令中要写入内存/外设的数据存放在 rs2 (reg_data2) 中
    // 计算地址时才应该引入立即数偏移。这里对数据选择通道进行了完美修正。
    wire [31:0] alu_src2 = is_alu_imm ? imm_i : is_store ? imm_s : reg_data2;
    reg  [31:0] alu_res;

    always @(*) begin
        if (is_alu_reg && funct7[5]) alu_res = reg_data1 - alu_src2; // SUB
        else if (funct3 == 3'h7)     alu_res = reg_data1 & alu_src2; // AND
        else if (funct3 == 3'h6)     alu_res = reg_data1 | alu_src2; // OR
        else                         alu_res = reg_data1 + alu_src2; // ADD / ADDI / Address Calc
    end

    // 分支与跳转控制
    wire change_pc = (is_beq && (reg_data1 == reg_data2)) || shift_right;
    assign next_pc = change_pc ? (pc + (shift_right ? imm_j : imm_b)) : (pc + 4);
    assign reg_write_data = shift_right ? (pc + 4) : is_load ? data_mem_read : alu_res;

    // -------------------------------------------------------------
    // 4. 统一数据与指令存储器 (RAM) + 简易外设总线
    // -------------------------------------------------------------
    reg [31:0] ram [0:63]; // 256 字节微型内存
    wire [31:0] data_mem_read = ram[alu_res[7:2]];

    // 读指令 (通过 PC 地址)
    assign instr = ram[pc[7:2]];

    // 写内存与写外设 LED
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            o_led <= 8'h00;
        end else if (is_store) begin
            // 只要是 sw 指令，就直接把寄存器传递出来的原始数据锁存到 o_led 端口
            o_led <= reg_data2[7:0]; 
            ram[alu_res[7:2]] <= reg_data2; // 普通内存空间同步写入
        end
    end

endmodule
