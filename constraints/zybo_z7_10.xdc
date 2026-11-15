## NusantaraCORE Constraints for Digilent Zybo Z7-10 (xc7z010clg400-1)

## System Clock (50 MHz core clock target on board clock pin K17)
set_property -dict { PACKAGE_PIN K17   IOSTANDARD LVCMOS33 } [get_ports { clk }];
create_clock -add -name sys_clk_pin -period 20.000 -waveform {0.000 10.000} [get_ports { clk }];

## Reset (BTN0, active-low) and External Interrupt (BTN1)
set_property -dict { PACKAGE_PIN K18   IOSTANDARD LVCMOS33 } [get_ports { rst_n }];
set_property -dict { PACKAGE_PIN P16   IOSTANDARD LVCMOS33 } [get_ports { irq_ext_i }];

## GPIO / Debug LEDs (LD0 - LD3)
set_property -dict { PACKAGE_PIN M14   IOSTANDARD LVCMOS33 } [get_ports { gpio_o[0] }];
set_property -dict { PACKAGE_PIN M15   IOSTANDARD LVCMOS33 } [get_ports { gpio_o[1] }];
set_property -dict { PACKAGE_PIN G14   IOSTANDARD LVCMOS33 } [get_ports { gpio_o[2] }];
set_property -dict { PACKAGE_PIN D18   IOSTANDARD LVCMOS33 } [get_ports { gpio_o[3] }];

## Low-Noise Analog Sleep Indicator (RGB LED LD6 Red)
set_property -dict { PACKAGE_PIN V16   IOSTANDARD LVCMOS33 } [get_ports { sleep_o }];

## 12-bit ADC Sample Input (Pmod Header JC[0:7] + JE[0:3])
set_property -dict { PACKAGE_PIN V15   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[0] }];
set_property -dict { PACKAGE_PIN W15   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[1] }];
set_property -dict { PACKAGE_PIN T11   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[2] }];
set_property -dict { PACKAGE_PIN T10   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[3] }];
set_property -dict { PACKAGE_PIN W14   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[4] }];
set_property -dict { PACKAGE_PIN Y14   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[5] }];
set_property -dict { PACKAGE_PIN T12   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[6] }];
set_property -dict { PACKAGE_PIN U12   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[7] }];
set_property -dict { PACKAGE_PIN V12   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[8] }];
set_property -dict { PACKAGE_PIN W16   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[9] }];
set_property -dict { PACKAGE_PIN J15   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[10] }];
set_property -dict { PACKAGE_PIN H15   IOSTANDARD LVCMOS33 } [get_ports { adc_sample_i[11] }];

## 12-bit DAC Code Output (Pmod Header JD[0:7] + JE[4:7])
set_property -dict { PACKAGE_PIN T14   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[0] }];
set_property -dict { PACKAGE_PIN T15   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[1] }];
set_property -dict { PACKAGE_PIN P14   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[2] }];
set_property -dict { PACKAGE_PIN R14   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[3] }];
set_property -dict { PACKAGE_PIN U14   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[4] }];
set_property -dict { PACKAGE_PIN U15   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[5] }];
set_property -dict { PACKAGE_PIN V17   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[6] }];
set_property -dict { PACKAGE_PIN V18   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[7] }];
set_property -dict { PACKAGE_PIN V13   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[8] }];
set_property -dict { PACKAGE_PIN U17   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[9] }];
set_property -dict { PACKAGE_PIN T17   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[10] }];
set_property -dict { PACKAGE_PIN Y17   IOSTANDARD LVCMOS33 } [get_ports { dac_code_o[11] }];

## I/O Timing Constraints (relative to 50 MHz system clock; async board I/O false-pathed)
set_input_delay  -clock sys_clk_pin -max 2.000 [get_ports { rst_n irq_ext_i adc_sample_i[*] }];
set_input_delay  -clock sys_clk_pin -min 0.000 [get_ports { rst_n irq_ext_i adc_sample_i[*] }];
set_output_delay -clock sys_clk_pin -max 2.000 [get_ports { gpio_o[*] sleep_o dac_code_o[*] }];
set_output_delay -clock sys_clk_pin -min 0.000 [get_ports { gpio_o[*] sleep_o dac_code_o[*] }];

set_false_path -from [get_ports { rst_n irq_ext_i adc_sample_i[*] }];
set_false_path -to   [get_ports { gpio_o[*] sleep_o dac_code_o[*] }];
