`timescale 1ns/1ps

module tb_nusantara_soc;

    localparam CLK_HALF_PERIOD = 10; // 20 ns period = 50 MHz
    localparam MAX_CYCLES      = 20000;

    localparam [11:0] ADC_SAMPLE_VAL = 12'h6B8; // 1720 decimal
    localparam [11:0] DAC_SCALED_EXP = 12'h50A; // (1720 * 3) / 4 = 1290
    localparam [3:0]  GPIO_EXP       = 4'hA;
    localparam [31:0] PASS_SIGNATURE = 32'hCAFE_BABE;

    reg         clk;
    reg         rst_n;
    reg  [11:0] adc_sample_i;
    wire [11:0] dac_code_o;
    wire [3:0]  gpio_o;
    wire        sleep_o;
    reg         irq_ext_i;

    nusantara_soc #(
        .IMEM_DEPTH (4096),
        .DMEM_DEPTH (4096),
        .INIT_FILE  ("tb/test_prog.hex")
    ) dut (
        .clk          (clk),
        .rst_n        (rst_n),
        .adc_sample_i (adc_sample_i),
        .dac_code_o   (dac_code_o),
        .gpio_o       (gpio_o),
        .sleep_o      (sleep_o),
        .irq_ext_i    (irq_ext_i)
    );

    initial begin
        clk = 1'b0;
        forever #CLK_HALF_PERIOD clk = ~clk;
    end

    integer cycle_cnt;
    integer sleep_cycles;
    reg     saw_sleep;
    reg     prev_sleep;
    reg [31:0] prev_stage;
    reg [31:0] dmem_result;
    reg [31:0] dmem_stage;
    reg [31:0] dmem_actual;
    reg [31:0] dmem_expected;
    integer    errors;

    initial begin
        rst_n        = 1'b0;
        adc_sample_i = ADC_SAMPLE_VAL;
        irq_ext_i    = 1'b0;
        cycle_cnt    = 0;
        sleep_cycles = 0;
        saw_sleep    = 1'b0;
        prev_sleep   = 1'b0;
        prev_stage   = 32'hFFFF_FFFF;
        errors       = 0;

        // Hold synchronous active-low reset for 5 clock cycles
        repeat (5) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        $display("[TB] Reset released at time %0t ns", $time);

        while (cycle_cnt < MAX_CYCLES) begin
            @(posedge clk);
            #1;
            cycle_cnt = cycle_cnt + 1;

            // Track WFI low-noise sleep assertion
            if (sleep_o) begin
                saw_sleep    = 1'b1;
                sleep_cycles = sleep_cycles + 1;
                if (!prev_sleep) begin
                    $display("[TB] Cycle %0d: sleep_o ASSERTED (entered WFI low-noise sleep)", cycle_cnt);
                end
            end else if (prev_sleep) begin
                $display("[TB] Cycle %0d: sleep_o DEASSERTED (woke after %0d sleep cycles)", cycle_cnt, sleep_cycles);
            end
            prev_sleep = sleep_o;

            // Inspect DMEM mailbox words
            dmem_result   = dut.u_dmem.mem[0];
            dmem_stage    = dut.u_dmem.mem[1];
            dmem_actual   = dut.u_dmem.mem[2];
            dmem_expected = dut.u_dmem.mem[3];

            if (dmem_stage !== prev_stage && (^dmem_stage !== 1'bx)) begin
                $display("[TB] Cycle %0d: Entered test stage %0d", cycle_cnt, dmem_stage);
                prev_stage = dmem_stage;
            end

            // Check firmware FAIL signature
            if (dmem_result[31:16] === 16'hDEAD) begin
                $display("[TB] ERROR: Firmware assertion failed at cycle %0d!", cycle_cnt);
                $display("       Stage      = %0d", dmem_stage);
                $display("       Fail Code  = 0x%08h (check ID %0d)", dmem_result, dmem_result[15:0]);
                $display("       Actual     = 0x%08h", dmem_actual);
                $display("       Expected   = 0x%08h", dmem_expected);
                $display("TESTBENCH_FAIL");
                $finish;
            end

            // Check firmware PASS signature
            if (dmem_result === PASS_SIGNATURE) begin
                $display("[TB] Cycle %0d: Firmware PASS signature 0x%08h observed!", cycle_cnt, dmem_result);

                if (!saw_sleep || sleep_cycles < 1) begin
                    $display("[TB] ERROR: sleep_o was never asserted during WFI!");
                    errors = errors + 1;
                end
                if (sleep_o !== 1'b0) begin
                    $display("[TB] ERROR: sleep_o is still high after completion!");
                    errors = errors + 1;
                end
                if (dac_code_o !== DAC_SCALED_EXP) begin
                    $display("[TB] ERROR: dac_code_o mismatch: got 0x%03h, expected 0x%03h", dac_code_o, DAC_SCALED_EXP);
                    errors = errors + 1;
                end
                if (gpio_o !== GPIO_EXP) begin
                    $display("[TB] ERROR: gpio_o mismatch: got 0x%01h, expected 0x%01h", gpio_o, GPIO_EXP);
                    errors = errors + 1;
                end

                if (errors == 0) begin
                    $display("============================================================");
                    $display("  NusantaraCORE SoC Verification: ALL CHECKS PASSED!");
                    $display("  Cycles        : %0d", cycle_cnt);
                    $display("  WFI Sleep     : %0d cycles (verified assert & wake)", sleep_cycles);
                    $display("  ADC Sample    : 0x%03h (%0d)", adc_sample_i, adc_sample_i);
                    $display("  DAC Output    : 0x%03h (%0d)", dac_code_o, dac_code_o);
                    $display("  GPIO Output   : 0x%01h", gpio_o);
                    $display("  PASS Signature: 0x%08h", dmem_result);
                    $display("============================================================");
                    $display("TESTBENCH_PASS");
                end else begin
                    $display("[TB] ERROR: %0d top-level output check(s) failed.", errors);
                    $display("TESTBENCH_FAIL");
                end
                $finish;
            end
        end

        // Timeout
        $display("[TB] ERROR: Simulation TIMEOUT after %0d cycles!", MAX_CYCLES);
        $display("       Last Stage = 0x%08h", dut.u_dmem.mem[1]);
        $display("       Result     = 0x%08h", dut.u_dmem.mem[0]);
        $display("       sleep_o    = %b (saw_sleep=%b, sleep_cycles=%0d)", sleep_o, saw_sleep, sleep_cycles);
        $display("       dac_code_o = 0x%03h, gpio_o = 0x%01h", dac_code_o, gpio_o);
        $display("TESTBENCH_FAIL");
        $finish;
    end

endmodule
