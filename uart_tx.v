`timescale 1ns / 1ps
module uart_tx #(
    parameter CLK_FREQ = 50_000_000,
    parameter BAUD_RATE = 115200
)(
    input  wire       clk,
    input  wire       rst_n,
    input  wire [7:0] data,
    input  wire       start,
    output reg        tx,
    output reg        busy
);
    localparam BIT_TMR = CLK_FREQ / BAUD_RATE;
    
    reg [3:0]  state;
    reg [15:0] timer;
    reg [7:0]  tx_data;
    reg [2:0]  bit_cnt;
    
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= 0; tx <= 1; busy <= 0; timer <= 0; bit_cnt <= 0; tx_data <= 0;
        end else begin
            case (state)
                0: begin
                    tx <= 1;
                    if (start) begin
                        tx_data <= data; busy <= 1; state <= 1; timer <= 0;
                    end else busy <= 0;
                end
                1: begin // 发送起始位
                    tx <= 0;
                    if (timer == BIT_TMR - 1) begin timer <= 0; state <= 2; bit_cnt <= 0; end
                    else timer <= timer + 1;
                end
                2: begin // 发送数据位
                    tx <= tx_data[0];
                    if (timer == BIT_TMR - 1) begin
                        timer <= 0; tx_data <= {1'b0, tx_data[7:1]};
                        if (bit_cnt == 7) state <= 3;
                        else bit_cnt <= bit_cnt + 1;
                    end else timer <= timer + 1;
                end
                3: begin // 发送停止位
                    tx <= 1;
                    if (timer == BIT_TMR - 1) begin timer <= 0; state <= 0; end
                    else timer <= timer + 1;
                end
            endcase
        end
    end
endmodule