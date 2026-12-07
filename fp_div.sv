// fp_div: combinational mantissa divider for FP8 (1:4:3).
// Pure datapath: no handshake and no special-case handling (fp8_alu does both).
// Inputs come from fp8_unpack: effective exponents (denormal -> 1) and {hidden, frac}.
// Rounding, overflow and underflow are handled by the shared fp8_normalize.
module fp_div #(
    parameter int EXP_W  = 4,
    parameter int FRAC_W = 3
) (
    input  logic                sign_a, sign_b,
    input  logic [EXP_W-1:0]    exp_a, exp_b,       // effective exponents
    input  logic [FRAC_W:0]     frac_a, frac_b,     // {hidden, frac}
    output logic                sign_out,
    output logic [EXP_W-1:0]    exp_out,
    output logic [FRAC_W-1:0]   man_out,
    output logic                overflow,
    output logic                underflow
);

    localparam int M    = FRAC_W + 1;                 // mantissa width incl. hidden bit
    localparam int BIAS = (1 << (EXP_W - 1)) - 1;     // 7
    localparam int EW   = EXP_W + 3;                  // wide signed exponent
    localparam int NQ   = M + 2;                      // quotient bits
    localparam int NW   = 2 * M + 1;                  // numerator width

    // ---- normalize denormal mantissas so the MSB is 1 ----
    logic [M-1:0]         ma, mb;
    logic signed [EW-1:0] ea, eb;

    always_comb begin
        ma = frac_a;
        mb = frac_b;
        ea = {{(EW-EXP_W){1'b0}}, exp_a};
        eb = {{(EW-EXP_W){1'b0}}, exp_b};
        for (int i = 0; i < M-1; i++) begin
            if (!ma[M-1]) begin ma = ma << 1; ea = ea - EW'(1); end
            if (!mb[M-1]) begin mb = mb << 1; eb = eb - EW'(1); end
        end
    end

    // ---- divide: quo = floor(ma * 2^(M+1) / mb), ratio in (0.5, 2) ----
    logic [NW-1:0] num;
    logic [M-1:0]  mb_s;
    logic [NQ-1:0] quo;
    logic          rem_nz;

    assign num    = {ma, {(M+1){1'b0}}};
    assign mb_s   = (mb == '0) ? M'(1) : mb;          // zero divisor is overridden by the ALU
    assign quo    = NQ'(num / NW'(mb_s));
    assign rem_nz = |(num % NW'(mb_s));

    // ---- exponent, then shared normalize/round/pack ----
    logic signed [EW-1:0]    exp_q;
    logic signed [EXP_W+1:0] exp_m1;

    assign exp_q  = ea - eb + EW'(BIAS);
    assign exp_m1 = (EXP_W+2)'(exp_q - EW'(1));

    fp8_normalize #(.EXP_W(EXP_W), .FRAC_W(FRAC_W), .IN_W(NQ+1)) u_norm (
        .in_sign(sign_a ^ sign_b), .in_exp(exp_m1), .in_man({quo, rem_nz}),
        .out_sign(sign_out), .out_exp(exp_out), .out_man(man_out),
        .ovf(overflow), .unf(underflow));

endmodule
