// fp_mult: combinational multiplier for FP8 (1:4:3, bias 7).
// Pure datapath: special cases are handled by fp8_alu.
// Inputs come from fp8_unpack: effective exponents (denormal -> 1) and {hidden, frac}.
module fp_mult (
    input  logic       sign_a, sign_b,
    input  logic [3:0] exp_a, exp_b,        // effective exponents
    input  logic [3:0] frac_a, frac_b,      // {hidden, frac}
    output logic       sign_out,
    output logic [3:0] exp_out,
    output logic [2:0] man_out,
    output logic       overflow, underflow
);

    logic [7:0]        prod;
    logic signed [5:0] e_in;

    assign prod = frac_a * frac_b;

    // value = prod/64 * 2^(ea+eb-14). The normalizer's in_exp is the exponent
    // for a leading one at bit 6, so in_exp = ea + eb - 7.
    assign e_in = 6'(exp_a) + 6'(exp_b) - 6'd7;

    fp8_normalize u_norm (
        .in_sign(sign_a ^ sign_b), .in_exp(e_in), .in_man(prod),
        .out_sign(sign_out), .out_exp(exp_out), .out_man(man_out),
        .ovf(overflow), .unf(underflow));

endmodule
