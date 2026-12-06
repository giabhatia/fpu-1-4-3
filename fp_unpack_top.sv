// ============================================================================
// FP8 ALU - format: S | E[3:0] | M[2:0], bias = 7
//   E==0000, M==0 -> zero
//   E==0000, M!=0 -> denormal (hidden bit 0, effective exponent 1)
//   E==1111, M==0 -> infinity
//   E==1111, M[2]=1 -> qNaN (quiet bit = M[2])
//   E==1111, M[2]=0, M!=0 -> sNaN
// ============================================================================

// ----------------------------------------------------------------------------
// UNPACK
// ----------------------------------------------------------------------------
module fp8_unpack (
    input  logic [7:0] op,
    output logic       sign,
    output logic [3:0] exp, // raw exponent field
    output logic [2:0] man, // raw mantissa field
    output logic [3:0] exp_eff, // exponent to use in math (denormal -> 1)
    output logic [3:0] man_full, // {hidden, M[2:0]}
    output logic is_zero,
    output logic is_denorm,
    output logic is_inf,
    output logic is_nan,
    output logic is_qnan,
    output logic is_snan
);
    assign sign = op[7];
    assign exp = op[6:3];
    assign man = op[2:0];

    wire exp_zero = (exp == 4'b0000);
    wire exp_ones = (exp == 4'b1111);
    wire man_zero = (man == 3'b000);

    assign is_zero = exp_zero &  man_zero;
    assign is_denorm = exp_zero & ~man_zero;
    assign is_inf = exp_ones &  man_zero;
    assign is_nan = exp_ones & ~man_zero;
    assign is_qnan = is_nan &  man[2];
    assign is_snan = is_nan & ~man[2];

    assign exp_eff = exp_zero ? 4'd1 : exp;
    assign man_full  = {~exp_zero, man};
endmodule

// ----------------------------------------------------------------------------
// SPECIAL CASE DETECTOR (op-aware)
//   sp_valid : result is forced, bypasses normalizer
//   sp_kind : 00 zero, 01 inf, 10 qNaN
// ----------------------------------------------------------------------------
module fp8_special_detect (
    input logic [1:0] op, // 00 add, 01 sub, 10 mul, 11 div
    input logic a_sign, b_sign,
    input logic a_zero, a_inf, a_nan, a_snan,
    input logic b_zero, b_inf, b_nan, b_snan,
    output logic sp_valid,
    output logic [1:0] sp_kind,
    output logic sp_sign,
    output logic sp_invalid
);
    localparam ADD = 2'b00, SUB = 2'b01, MUL = 2'b10, DIV = 2'b11;
    localparam K_ZERO = 2'b00, K_INF = 2'b01, K_QNAN = 2'b10;

    wire b_sign_eff = (op == SUB) ? ~b_sign : b_sign; // sub = add with flipped B
    wire prod_sign  = a_sign ^ b_sign;

    always_comb begin
        sp_valid = 1'b0;
        sp_kind = K_ZERO;
        sp_sign = 1'b0;
        sp_invalid = 1'b0;

        if (a_nan | b_nan) begin // any NaN in -> qNaN out
            sp_valid = 1'b1;
            sp_kind = K_QNAN;
            sp_invalid = a_snan | b_snan; // only sNaN raises invalid
        end else begin
            case (op)
            ADD, SUB: begin
                if (a_inf & b_inf & (a_sign != b_sign_eff)) begin // inf - inf
                    sp_valid = 1'b1; sp_kind = K_QNAN; sp_invalid = 1'b1;
                end else if (a_inf) begin
                    sp_valid = 1'b1; sp_kind = K_INF; sp_sign = a_sign;
                end else if (b_inf) begin
                    sp_valid = 1'b1; sp_kind = K_INF; sp_sign = b_sign_eff;
                end
                // zero operands handled by datapath (x + 0 = x)
            end
            MUL: begin
                if ((a_inf & b_zero) | (a_zero & b_inf)) begin // 0 * inf
                    sp_valid = 1'b1; sp_kind = K_QNAN; sp_invalid = 1'b1;
                end else if (a_inf | b_inf) begin
                    sp_valid = 1'b1; sp_kind = K_INF;  sp_sign = prod_sign;
                end else if (a_zero | b_zero) begin
                    sp_valid = 1'b1; sp_kind = K_ZERO; sp_sign = prod_sign;
                end
            end
            DIV: begin
                if ((a_zero & b_zero) | (a_inf & b_inf)) begin // 0/0, inf/inf
                    sp_valid = 1'b1; sp_kind = K_QNAN; sp_invalid = 1'b1;
                end else if (a_inf | b_zero) begin // inf/x, x/0
                    sp_valid = 1'b1; sp_kind = K_INF;  sp_sign = prod_sign;
                end else if (a_zero | b_inf) begin // 0/x, x/inf
                    sp_valid = 1'b1; sp_kind = K_ZERO; sp_sign = prod_sign;
                end
            end
            endcase
        end
    end
endmodule

// ----------------------------------------------------------------------------
// SPECIAL CASE ENCODER  -> 8-bit packed special result
// ----------------------------------------------------------------------------
module fp8_special_encode (
    input  logic [1:0] sp_kind,
    input  logic sp_sign,
    output logic [7:0] sp_result
);
    always_comb begin
        case (sp_kind)
            2'b00: sp_result = {sp_sign, 4'b0000, 3'b000}; // zero
            2'b01: sp_result = {sp_sign, 4'b1111, 3'b000}; // inf
            default: sp_result = {1'b0, 4'b1111, 3'b100}; // qNaN
        endcase
    end
endmodule

// ----------------------------------------------------------------------------
// TOP LEVEL
//
// Common datapath result format (all three units drive this into the 4-to-1 mux):
//   res_sign
//   res_exp [5:0] signed : biased exponent of the 2^0 bit of res_man (may be <=0 or >=15)
//   res_man [7:0] : unsigned, binary point after bit 6 (bit7 = 2^1, bit6 = 2^0,
//                   bits[5:0] = fraction).  value = res_man/64 * 2^(res_exp-7)
//   e.g. MUL: 1.xxx * 1.xxx gives 2 int + 6 frac bits, exactly this format.
// ----------------------------------------------------------------------------
module fp8_alu (
    input logic [7:0] opa,
    input logic [7:0] opb,
    input logic [1:0] op, // 00 add, 01 sub, 10 mul, 11 div
    output logic [7:0] fpout,
    output logic overflow,
    output logic underflow,
    output logic invalid
);
    // ---------------- unpack ----------------
    logic a_s, b_s;
    logic [3:0] a_e, b_e, a_ee, b_ee, a_mf, b_mf;
    logic [2:0] a_m, b_m;
    logic a_zero, a_den, a_inf, a_nan, a_qnan, a_snan;
    logic b_zero, b_den, b_inf, b_nan, b_qnan, b_snan;

    fp8_unpack ua (.op(opa), .sign(a_s), .exp(a_e), .man(a_m), .exp_eff(a_ee),
                   .man_full(a_mf), .is_zero(a_zero), .is_denorm(a_den),
                   .is_inf(a_inf), .is_nan(a_nan), .is_qnan(a_qnan), .is_snan(a_snan));
    fp8_unpack ub (.op(opb), .sign(b_s), .exp(b_e), .man(b_m), .exp_eff(b_ee),
                   .man_full(b_mf), .is_zero(b_zero), .is_denorm(b_den),
                   .is_inf(b_inf), .is_nan(b_nan), .is_qnan(b_qnan), .is_snan(b_snan));

    // ---------------- datapaths ----------------
    logic as_sign, mul_sign, div_sign;
    logic [5:0] as_exp, mul_exp, div_exp;
    logic [7:0] as_man, mul_man, div_man;

    // Add/Sub: exponent difference -> right shift -> add/sub  (sub = flip B sign)
    fp8_addsub u_addsub (
        .a_sign(a_s), .a_exp(a_ee), .a_man(a_mf),
        .b_sign(b_s), .b_exp(b_ee), .b_man(b_mf),
        .sub(op[0]),
        .res_sign(as_sign), .res_exp(as_exp), .res_man(as_man));

    // Mul: exp adder (ea + eb - 7), 4x4 multiplier
    fp8_mul u_mul (
        .a_sign(a_s), .a_exp(a_ee), .a_man(a_mf),
        .b_sign(b_s), .b_exp(b_ee), .b_man(b_mf),
        .res_sign(mul_sign), .res_exp(mul_exp), .res_man(mul_man));

    // Div: exp subtractor (ea - eb + 7), 7/4 divider
    fp8_div u_div (
        .a_sign(a_s), .a_exp(a_ee), .a_man(a_mf),
        .b_sign(b_s), .b_exp(b_ee), .b_man(b_mf),
        .res_sign(div_sign), .res_exp(div_exp), .res_man(div_man));

    // ---------------- 4-to-1 mux ----------------
    logic mx_sign;
    logic [5:0] mx_exp;
    logic [7:0] mx_man;

    always_comb begin
        case (op)
            2'b00, 2'b01: begin mx_sign = as_sign;  mx_exp = as_exp;  mx_man = as_man;  end
            2'b10: begin mx_sign = mul_sign; mx_exp = mul_exp; mx_man = mul_man; end
            2'b11: begin mx_sign = div_sign; mx_exp = div_exp; mx_man = div_man; end
            default: begin mx_sign = 1'b0;     mx_exp = '0;      mx_man = '0;      end
        endcase
    end

    // ---------------- normalize & truncate ----------------
    // LZD -> barrel shift -> exponent adjust -> drop extra mantissa bits
    // Also reports overflow (exp >= 15) / underflow (exp <= 0, flush or denorm)
    logic n_sign, n_ovf, n_unf;
    logic [3:0] n_exp;
    logic [2:0] n_man;

    fp8_normalize u_norm (
        .in_sign(mx_sign), .in_exp(mx_exp), .in_man(mx_man),
        .out_sign(n_sign), .out_exp(n_exp), .out_man(n_man),
        .ovf(n_ovf), .unf(n_unf));

    // ---------------- bus packer ----------------
    logic [7:0] packed_result;
    assign packed_result = {n_sign, n_exp, n_man}; // {S, E[3:0], M[2:0]}

    // ---------------- special cases ----------------
    logic sp_valid, sp_sign, sp_invalid;
    logic [1:0] sp_kind;
    logic [7:0] sp_result;

    fp8_special_detect u_spdet (
        .op(op), .a_sign(a_s), .b_sign(b_s),
        .a_zero(a_zero), .a_inf(a_inf), .a_nan(a_nan), .a_snan(a_snan),
        .b_zero(b_zero), .b_inf(b_inf), .b_nan(b_nan), .b_snan(b_snan),
        .sp_valid(sp_valid), .sp_kind(sp_kind), .sp_sign(sp_sign),
        .sp_invalid(sp_invalid));

    fp8_special_encode u_spenc (.sp_kind(sp_kind), .sp_sign(sp_sign), .sp_result(sp_result));

    // ---------------- 2-to-1 output mux ----------------
    assign fpout = sp_valid ? sp_result : packed_result;

    // ---------------- flag & exception logic ----------------
    // Special cases never raise overflow/underflow from the datapath
    // (x/0 -> inf is exact, inf inputs propagate exactly).
    assign invalid = sp_invalid;
    assign overflow = ~sp_valid & n_ovf;
    assign underflow = ~sp_valid & n_unf;
endmodule
