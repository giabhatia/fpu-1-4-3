// divider for FPU 1-4-3
module fpu_div #(
  parameter int EXP_W = 4,
  parameter int FRAC_W = 3
)(
  input logic      clk,
  input logic      rst_n,
  input logic[EXP_W+FRAC)W:0] a, // dividend
  input logc[EXP_W+FRAC_W:0] b, // divisor
  output logic    busy,
  output logic    valid_out,
  output logic[EXP_W+FRAC_W:0] result,
  output logic    overflow,
  output logic    underflow,
  output logic    invalid
);
