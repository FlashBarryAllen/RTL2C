module rcv #(
    parameter DATA_WIDTH = 8
) (
    input clk,
    input rst_n,
    input data_in,
    input data_valid_in,
    output reg [DATA_WIDTH-1:0] data_out,
    output reg recv_done
);

    reg [DATA_WIDTH-1:0] recv_reg;
    reg [2:0] bit_counter;
    reg receiving;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            recv_reg <= 0;
            bit_counter <= 0;
            receiving <= 0;
            data_out <= 0;
            recv_done <= 0;
        end else begin
            if (data_valid_in && !receiving) begin
                receiving <= 1;
                bit_counter <= 0;
                recv_reg <= 0;
                recv_done <= 0;
            end else if (receiving) begin
                recv_reg <= recv_reg | (data_in << bit_counter); // 接收数据并移位
                if (bit_counter == DATA_WIDTH - 1) begin
                    receiving <= 0;
                    data_out <= recv_reg;
                    recv_done <= 1; // 接收完成后置高 recv_done 一个时钟周期
                end else begin
                    bit_counter <= bit_counter + 1;
                    recv_done <= 0;
                end
            end else begin
                recv_done <= 0;
            end
        end
    end

endmodule