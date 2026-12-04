// 8-bit floating-point multiplier, format 1:4:3

module multiplier #(
	parameter int EXP_W = 4,
	parameter int FRAC_W = 3
) (
	input logic			clk,
	input logic			rst_n,
	input logic			valid_in,
	input logic[EXP_W+FRAC_W:0]	a,
	input logic [EXP_W+FRAC_W:0]	b,
	output logic			valid_out,
	output logic [EXP_W+FRAC_W:0]	result,
	output logic			overflow,
	output logic			underflow,
	output logic			invlaid		//NaN produced
);
