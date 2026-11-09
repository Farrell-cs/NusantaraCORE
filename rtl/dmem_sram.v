module dmem_sram #(
    parameter DEPTH = 4096
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        req_i,
    input  wire        we_i,
    input  wire [3:0]  wstrb_i,
    input  wire [31:0] addr_i,
    input  wire [31:0] wdata_i,
    output reg  [31:0] rdata_o,
    output reg         rvalid_o
);

    function integer clog2;
        input integer value;
        integer v;
        begin
            v = value - 1;
            for (clog2 = 0; v > 0; clog2 = clog2 + 1) begin
                v = v >> 1;
            end
        end
    endfunction

    localparam ADDR_WIDTH = (DEPTH > 1) ? clog2(DEPTH) : 1;

    wire [ADDR_WIDTH-1:0] word_addr;
    wire [3:0]            byte_we;

    assign word_addr = addr_i[ADDR_WIDTH+1:2];
    assign byte_we   = we_i ? wstrb_i : 4'b0000;

    reg [31:0] mem [0:DEPTH-1];

    always @(posedge clk) begin
        if (req_i) begin
            if (byte_we[0]) mem[word_addr][7:0]   <= wdata_i[7:0];
            if (byte_we[1]) mem[word_addr][15:8]  <= wdata_i[15:8];
            if (byte_we[2]) mem[word_addr][23:16] <= wdata_i[23:16];
            if (byte_we[3]) mem[word_addr][31:24] <= wdata_i[31:24];
            rdata_o <= mem[word_addr];
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            rvalid_o <= 1'b0;
        end else begin
            rvalid_o <= req_i;
        end
    end

endmodule
