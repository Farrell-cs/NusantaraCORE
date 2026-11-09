module imem_sram #(
    parameter DEPTH     = 4096,
    parameter INIT_FILE = ""
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        req_i,
    input  wire [31:0] addr_i,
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
    assign word_addr = addr_i[ADDR_WIDTH+1:2];

    reg [31:0] mem [0:DEPTH-1];

    generate
        if (INIT_FILE != "") begin : gen_init
            integer i;
            initial begin
                for (i = 0; i < DEPTH; i = i + 1) begin
                    mem[i] = 32'h0000_0013;
                end
                $readmemh(INIT_FILE, mem);
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (req_i) begin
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
