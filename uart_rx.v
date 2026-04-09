`timescale 1ns / 1ps
module uart_rx #(
    parameter CLK_FREQ = 50_000_000, // 默认 100MHz 系统时钟
    parameter BAUD_RATE = 115200      // 默认波特率 115200
)(
    input  wire       clk,
    input  wire       rst_n,
    input  wire       rx,
    output reg [7:0]  data,
    output reg        valid
);
    localparam BIT_TMR = CLK_FREQ / BAUD_RATE;
    
    reg [1:0] rx_sync;
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) rx_sync <= 2'b11;
        else rx_sync <= {rx_sync[0], rx};
    end
    
    reg [3:0]  state;
    reg [15:0] timer;
    reg [2:0]  bit_cnt;
    
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= 0; valid <= 0; timer <= 0; bit_cnt <= 0; data <= 0;
        end else begin
            valid <= 0;
            case (state)
                0: begin
                    if (rx_sync[1] == 0) begin // 检测起始位
                        state <= 1; timer <= 0;
                    end
                end
                1: begin
                    if (timer == BIT_TMR/2) begin
                        if (rx_sync[1] == 0) begin state <= 2; timer <= 0; bit_cnt <= 0; end
                        else state <= 0; // 假起始位
                    end else timer <= timer + 1;
                end
                2: begin
                    if (timer == BIT_TMR - 1) begin
                        timer <= 0;
                        data <= {rx_sync[1], data[7:1]};
                        if (bit_cnt == 7) state <= 3;
                        else bit_cnt <= bit_cnt + 1;
                    end else timer <= timer + 1;
                end
                3: begin // 停止位
                    if (timer == BIT_TMR - 1) begin
                        valid <= 1; state <= 0; timer <= 0;
                    end else timer <= timer + 1;
                end
            endcase
        end
    end
endmodule