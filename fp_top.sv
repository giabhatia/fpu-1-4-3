// ============================================================================
// FP8 ALU top level  (S | E[3:0] | M[2:0], bias 7)
//
// Needs (compile together):
//   fp_unpack_specialcases_normalize.sv : fp8_unpack, fp8_special_detect,
//                                         fp8_special_encode, fp8_normalize
//   fp_addsub.sv, fp_mult.sv, fp_div.sv  : pure datapath units
//
// All special cases (NaN, Inf, zero, invalid) are handled here, in
// fp8_special_detect / fp8_special_encode, and override the datapath result.
// fp_mult, fp_div and the add/sub path all use fp8_normalize for rounding.
//
// Handshake: pulse `start` for one cycle with opa/opb/op held stable until
// valid_out. Every op finishes the cycle after start, so busy is always 0.
// Sample fpout and the flags on the cycle valid_out is high.
// ============================================================================
module fp8_alu (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       start,
    input  logic [7:0] opa,
    input  logic [7:0] opb,
    input  logic [1:0] op,          // 00 add, 01 sub, 10 mul, 11 div
    output logic       busy,
    output logic       valid_out,
    output logic [7:0] fpout,
    output logic       overflow,
    output logic       underflow,
    output logic       invalid
);

    localparam logic [1:0] OP_SUB = 2'b01;

    // ---------------- unpack ----------------
    logic       a_s, b_s;
    logic [3:0] a_ee, b_ee, a_mf, b_mf;
    logic       a_zero, a_inf, a_nan, a_snan;
    logic       b_zero, b_inf, b_nan, b_snan;

    fp8_unpack ua (.op(opa), .sign(a_s), .exp_eff(a_ee), .man_full(a_mf),
                   .is_zero(a_zero), .is_inf(a_inf), .is_nan(a_nan), .is_snan(a_snan));
    fp8_unpack ub (.op(opb), .sign(b_s), .exp_eff(b_ee), .man_full(b_mf),
                   .is_zero(b_zero), .is_inf(b_inf), .is_nan(b_nan), .is_snan(b_snan));

    // B's sign as seen by add/sub and the special-case logic (flipped for subtract).
    // For mul/div it equals b_s, so one signal serves every op.
    logic b_s_eff;
    assign b_s_eff = b_s ^ (op == OP_SUB);

    // ---------------- add / sub (+ normalizer) ----------------
    logic       as_sign;
    logic [3:0] as_exp;
    logic [7:0] as_sum;                 // {carry, hidden, M[2:0], G, R, S}

    fp_addsub u_addsub (
        .sa(a_s), .sb(b_s_eff), .ea(a_ee), .eb(b_ee), .fa(a_mf), .fb(b_mf),
        .res_sign(as_sign), .res_exp(as_exp), .res_sum(as_sum));

    logic       n_sign, n_ovf, n_unf;
    logic [3:0] n_exp;
    logic [2:0] n_man;

    fp8_normalize u_norm (
        .in_sign(as_sign), .in_exp({2'b00, as_exp}), .in_man(as_sum),
        .out_sign(n_sign), .out_exp(n_exp), .out_man(n_man),
        .ovf(n_ovf), .unf(n_unf));

    // ---------------- multiply ----------------
    logic       mul_s, mul_ovf, mul_unf;
    logic [3:0] mul_e;
    logic [2:0] mul_m;

    fp_mult u_mul (
        .sign_a(a_s), .sign_b(b_s), .exp_a(a_ee), .exp_b(b_ee),
        .frac_a(a_mf), .frac_b(b_mf),
        .sign_out(mul_s), .exp_out(mul_e), .man_out(mul_m),
        .overflow(mul_ovf), .underflow(mul_unf));

    // ---------------- divide ----------------
    logic       div_s, div_ovf, div_unf;
    logic [3:0] div_e;
    logic [2:0] div_m;

    fp_div #(.EXP_W(4), .FRAC_W(3)) u_div (
        .sign_a(a_s), .sign_b(b_s), .exp_a(a_ee), .exp_b(b_ee),
        .frac_a(a_mf), .frac_b(b_mf),
        .sign_out(div_s), .exp_out(div_e), .man_out(div_m),
        .overflow(div_ovf), .underflow(div_unf));

    // ---------------- result select ----------------
    logic [7:0] core_res;
    logic       core_ovf, core_unf;

    always_comb begin
        case (op)
            2'b00, 2'b01: begin
                core_res = {n_sign, n_exp, n_man};
                core_ovf = n_ovf;   core_unf = n_unf;
            end
            2'b10: begin
                core_res = {mul_s, mul_e, mul_m};
                core_ovf = mul_ovf; core_unf = mul_unf;
            end
            default: begin
                core_res = {div_s, div_e, div_m};
                core_ovf = div_ovf; core_unf = div_unf;
            end
        endcase
    end

    // ---------------- special cases (override all three units) ----------------
    logic       sp_valid, sp_sign, sp_invalid;
    logic [1:0] sp_kind;
    logic [7:0] sp_result;

    fp8_special_detect u_spdet (
        .op(op), .a_sign(a_s), .b_sign(b_s_eff),
        .a_zero(a_zero), .a_inf(a_inf), .a_nan(a_nan), .a_snan(a_snan),
        .b_zero(b_zero), .b_inf(b_inf), .b_nan(b_nan), .b_snan(b_snan),
        .sp_valid(sp_valid), .sp_kind(sp_kind), .sp_sign(sp_sign),
        .sp_invalid(sp_invalid));

    fp8_special_encode u_spenc (.sp_kind(sp_kind), .sp_sign(sp_sign), .sp_result(sp_result));

    assign fpout     = sp_valid ? sp_result : core_res;
    assign invalid   = sp_invalid;
    assign overflow  = ~sp_valid & core_ovf;
    assign underflow = ~sp_valid & core_unf;

    // ---------------- handshake ----------------
    logic valid_q;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) valid_q <= 1'b0;
        else        valid_q <= start;
    end

    assign busy      = 1'b0;
    assign valid_out = valid_q;

endmodule
