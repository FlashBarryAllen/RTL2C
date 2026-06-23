module snd #(
    parameter DATA_WIDTH = 8 // 数据位宽
) (
    input clk,
    input rst_n,
    input send_en,
    input [DATA_WIDTH-1:0] data_in,
    output reg data_out,
    output reg data_valid
);

    reg [DATA_WIDTH-1:0] shift_reg;
    reg [2:0] bit_counter; // 假设发送每个数据需要 DATA_WIDTH 个时钟周期
    reg sending;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            shift_reg <= 0;
            bit_counter <= 0;
            sending <= 0;
            data_out <= 0;
            data_valid <= 0;
        end else begin
            if (send_en && !sending) begin
                shift_reg <= data_in;
                bit_counter <= 0;
                sending <= 1;
                data_valid <= 0; // 开始发送时，data_valid 先置低
            end else if (sending) begin
                data_out <= shift_reg[0];
                shift_reg <= {shift_reg[DATA_WIDTH-2:0], 1'b0}; // 串行移位
                if (bit_counter == DATA_WIDTH - 1) begin
                    sending <= 0;
                    data_valid <= 1; // 发送完成后，data_valid 置高一个时钟周期
                end else begin
                    bit_counter <= bit_counter + 1;
                    data_valid <= 0;
                end
            end else begin
                data_valid <= 0;
            end
        end
    end

endmodule