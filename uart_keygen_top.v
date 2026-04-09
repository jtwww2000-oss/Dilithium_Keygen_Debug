`timescale 1ns / 1ps
module uart_keygen_top #(
    parameter CLK_FREQ  = 50_000_000,
    parameter BAUD_RATE = 115200
)(
    input  wire sys_clk_p, 
    input  wire sys_clk_n,
    input  wire rst_n,
    input  wire rx,
    output wire tx
);


// ==========================================
    // 0. 例化时钟管理单元 (Clocking Wizard)
    // ==========================================
    wire clk;   // 内部 50MHz 核心时钟
    wire locked;    // PLL 锁定信号，高电平表示时钟已稳定
    
    // 注意：Xilinx Clocking Wizard IP 的 reset 默认是高电平有效
    // 所以我们将低电平有效的 ext_rst_n 取反后接入
//    clk_wiz_0 u_clk_wiz (
//        .clk_in1  (sys_clk),
//        .reset    (~ext_rst_n), 
//        .clk_out1 (clk),
//        .locked   (locked)
//    );
      clk_wiz_0 u_clk_wiz
   (
    // Clock out ports
    .clk_out1(clk),     // output clk_out1
    // Status and control signals
    .reset(~rst_n), // input reset
    .locked(locked),       // output locked
   // Clock in ports
    .clk_in1_p(sys_clk_p),    // input clk_in1_p
    .clk_in1_n(sys_clk_n));    // input clk_in1_n

    // --- UART RX 连接 ---
    wire [7:0] rx_data;
    wire       rx_valid;
    uart_rx #(.CLK_FREQ(CLK_FREQ), .BAUD_RATE(BAUD_RATE)) u_rx (
        .clk(clk), .rst_n(rst_n), .rx(rx), .data(rx_data), .valid(rx_valid)
    );

    // --- UART TX 连接 ---
    reg  [7:0] tx_data;
    reg        tx_start;
    wire       tx_busy;
    uart_tx #(.CLK_FREQ(CLK_FREQ), .BAUD_RATE(BAUD_RATE)) u_tx (
        .clk(clk), .rst_n(rst_n), .data(tx_data), .start(tx_start), .tx(tx), .busy(tx_busy)
    );

    // --- KeyGen 连接 ---
    reg          keygen_start;
    reg  [255:0] seed;
    wire         keygen_done;
    
    wire         pk_valid;
    wire [8:0]   pk_addr;
    wire [31:0]  pk_data;
    
    wire         sk_valid;
    wire [9:0]   sk_addr;
    wire [31:0]  sk_data;

    KeyGen u_KeyGen (
        .clk(clk), .rst_n(rst_n), .start(keygen_start), .seed(seed),
        .done(keygen_done), .busy(),
        .pk_valid(pk_valid), .pk_addr(pk_addr), .pk(pk_data),
        .sk_valid(sk_valid), .sk_addr(sk_addr), .sk(sk_data)
    );

    // --- RAM 录制 ---
    (* ram_style = "block" *) reg [31:0] pk_ram [0:511];
    (* ram_style = "block" *) reg [31:0] sk_ram [0:1023];
    reg [8:0] max_pk_addr;
    reg [9:0] max_sk_addr;
    
    always @(posedge clk) begin
        if (pk_valid) begin pk_ram[pk_addr] <= pk_data; max_pk_addr <= pk_addr; end
        if (sk_valid) begin sk_ram[sk_addr] <= sk_data; max_sk_addr <= sk_addr; end
    end

    // --- BIN2HEX_ASCII 连接 ---
    reg         conv_start;
    reg  [31:0] conv_bin;
    wire        conv_ready;
    wire [63:0] conv_ascii; // 8 bytes for hex
    bin2hex_ascii u_bin2hex_ascii (
        .clk(clk), .rst_n(rst_n), .start(conv_start), .bin(conv_bin),
        .ready(conv_ready), .ascii_str(conv_ascii)
    );

    // --- 主状态机 ---
    localparam S_IDLE      = 0,  S_WAIT_SEED = 1,  S_KG_START = 2,  S_KG_WAIT = 3;
    localparam S_PK_HDR    = 4,  S_PK_READ   = 5,  S_PK_CONV  = 6,  S_PK_TX   = 7;
    localparam S_SK_HDR    = 8,  S_SK_READ   = 9,  S_SK_CONV  = 10, S_SK_TX   = 11;
    localparam S_DONE      = 12;
    
    reg [3:0]  state;
    reg [5:0]  seed_byte_cnt;
    reg [9:0]  ram_rd_addr;
    reg [3:0]  char_idx;
    reg [2:0]  header_idx;
    reg [63:0] ascii_buf;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE; seed <= 0; seed_byte_cnt <= 0;
            keygen_start <= 0; conv_start <= 0; tx_start <= 0;
            header_idx <= 0; char_idx <= 0;
        end else begin
            keygen_start <= 0; conv_start <= 0; tx_start <= 0;
            case (state)
                S_IDLE: begin
                    seed_byte_cnt <= 0;
                    if (rx_valid) begin
                        seed[seed_byte_cnt*8 +: 8] <= rx_data;
                        seed_byte_cnt <= seed_byte_cnt + 1;
                        state <= S_WAIT_SEED;
                    end
                end
                S_WAIT_SEED: begin
                    if (rx_valid) begin
                        seed[seed_byte_cnt*8 +: 8] <= rx_data;
                        if (seed_byte_cnt == 31) state <= S_KG_START;
                        else seed_byte_cnt <= seed_byte_cnt + 1;
                    end
                end
                S_KG_START: begin keygen_start <= 1; state <= S_KG_WAIT; end
                S_KG_WAIT: begin
                    if (keygen_done) begin header_idx <= 0; state <= S_PK_HDR; end
                end

                // ========== 发送 PK 标识符 ("PK:\r\n") ==========
                S_PK_HDR: begin
                    if (!tx_busy && !tx_start) begin
                        if (header_idx == 5) begin
                            ram_rd_addr <= 0; state <= S_PK_READ;
                        end else begin
                            case (header_idx)
                                0: tx_data <= 8'h50; // 'P'
                                1: tx_data <= 8'h4B; // 'K'
                                2: tx_data <= 8'h3A; // ':'
                                3: tx_data <= 8'h0D; // '\r'
                                4: tx_data <= 8'h0A; // '\n'
                                default: tx_data <= 8'h00;
                            endcase
                            tx_start <= 1; header_idx <= header_idx + 1;
                        end
                    end
                end
                // ========== 发送 PK 数据 ==========
                S_PK_READ: begin
                    conv_bin <= pk_ram[ram_rd_addr]; conv_start <= 1; state <= S_PK_CONV;
                end
                S_PK_CONV: begin
                    if (conv_ready) begin ascii_buf <= conv_ascii; char_idx <= 0; state <= S_PK_TX; end
                end
                S_PK_TX: begin
                    if (!tx_busy && !tx_start) begin
                        if (char_idx == 10) begin // 8位HEX + \r + \n
                            if (ram_rd_addr == max_pk_addr) begin header_idx <= 0; state <= S_SK_HDR; end 
                            else begin ram_rd_addr <= ram_rd_addr + 1; state <= S_PK_READ; end
                        end else begin
                            if (char_idx < 8) tx_data <= ascii_buf[(7 - char_idx)*8 +: 8];
                            else if (char_idx == 8) tx_data <= 8'h0D; // \r
                            else tx_data <= 8'h0A; // \n
                            tx_start <= 1; char_idx <= char_idx + 1;
                        end
                    end
                end

                // ========== 发送 SK 标识符 ("SK:\r\n") ==========
                S_SK_HDR: begin
                    if (!tx_busy && !tx_start) begin
                        if (header_idx == 5) begin
                            ram_rd_addr <= 0; state <= S_SK_READ;
                        end else begin
                            case (header_idx)
                                0: tx_data <= 8'h53; // 'S'
                                1: tx_data <= 8'h4B; // 'K'
                                2: tx_data <= 8'h3A; // ':'
                                3: tx_data <= 8'h0D; // '\r'
                                4: tx_data <= 8'h0A; // '\n'
                                default: tx_data <= 8'h00;
                            endcase
                            tx_start <= 1; header_idx <= header_idx + 1;
                        end
                    end
                end
                // ========== 发送 SK 数据 ==========
                S_SK_READ: begin
                    conv_bin <= sk_ram[ram_rd_addr]; conv_start <= 1; state <= S_SK_CONV;
                end
                S_SK_CONV: begin
                    if (conv_ready) begin ascii_buf <= conv_ascii; char_idx <= 0; state <= S_SK_TX; end
                end
                S_SK_TX: begin
                    if (!tx_busy && !tx_start) begin
                        if (char_idx == 10) begin // 8位HEX + \r + \n
                            if (ram_rd_addr == max_sk_addr) state <= S_DONE;
                            else begin ram_rd_addr <= ram_rd_addr + 1; state <= S_SK_READ; end
                        end else begin
                            if (char_idx < 8) tx_data <= ascii_buf[(7 - char_idx)*8 +: 8];
                            else if (char_idx == 8) tx_data <= 8'h0D; // \r
                            else tx_data <= 8'h0A; // \n
                            tx_start <= 1; char_idx <= char_idx + 1;
                        end
                    end
                end
                
                S_DONE: state <= S_IDLE; // 完成后回到 IDLE，等待下一个 seed
            endcase
        end
    end
endmodule