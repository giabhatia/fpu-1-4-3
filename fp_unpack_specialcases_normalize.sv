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
    output logic [3:0] exp_eff,    // exponent to use in math (denormal -> 1)
    output logic [3:0] man_full,   // {hidden, M[2:0]}
    output logic       is_zero,
    output logic       is_inf,
    output logic       is_nan,
    output logic       is_snan
);
    logic [3:0] e_raw;
    logic [2:0] m_raw;

    assign sign  = op[7];
    assign e_raw = op[6:3];
    assign m_raw = op[2:0];

    wire exp_zero = (e_raw == 4'b0000);
    wire exp_ones = (e_raw == 4'b1111);
    wire man_zero = (m_raw == 3'b000);

    assign is_zero = exp_zero &  man_zero;
    assign is_inf  = exp_ones &  man_zero;
    assign is_nan  = exp_ones & ~man_zero;
    assign is_snan = is_nan   & ~m_raw[2];

    assign exp_eff  = exp_zero ? 4'd1 : e_raw;
    assign man_full = {~exp_zero, m_raw};
endmodule

// ----------------------------------------------------------------------------
// SPECIAL CASE DETECTOR (op-aware)
//   sp_valid : result is forced, bypasses normalizer
//   sp_kind : 00 zero, 01 inf, 10 qNaN
// ----------------------------------------------------------------------------
module fp8_special_detect (
    input logic [1:0] op, // 00 add, 01 sub, 10 mul, 11 div
    input logic a_sign, b_sign, // effective B sign (flipped for SUB)
    input logic a_zero, a_inf, a_nan, a_snan,
    input logic b_zero, b_inf, b_nan, b_snan,
    output logic sp_valid,
    output logic [1:0] sp_kind,
    output logic sp_sign,
    output logic sp_invalid
);
    localparam ADD = 2'b00, SUB = 2'b01, MUL = 2'b10, DIV = 2'b11;
    localparam K_ZERO = 2'b00, K_INF = 2'b01, K_QNAN = 2'b10;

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
                if (a_inf & b_inf & (a_sign != b_sign)) begin // inf - inf
                    sp_valid = 1'b1; sp_kind = K_QNAN; sp_invalid = 1'b1;
                end else if (a_inf) begin
                    sp_valid = 1'b1; sp_kind = K_INF; sp_sign = a_sign;
                end else if (b_inf) begin
                    sp_valid = 1'b1; sp_kind = K_INF; sp_sign = b_sign;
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

// fp8_normalize: normalize + round (nearest-even) a raw add/sub result into FP8 (E4M3-style).
//
// Input convention:
//   in_man : unsigned magnitude, IN_W bits. Bit IN_W-2 is the "hidden bit" position,
//             bit IN_W-1 is the carry-out position, lower bits are fraction/guard/sticky bits.
//   in_exp  : signed biased exponent that applies when the leading one sits at bit IN_W-2.
//             (A leading one at IN_W-1 therefore means in_exp+1, one at IN_W-3 means in_exp-1, ...)
//
// Output format: bias = 2^(EXP_W-1)-1, out_exp = all ones is reserved for Inf/NaN,
// so ovf saturates to the max finite value (exp = 1110, man = 111) and sets `ovf`.
// Exact zero result gives +0.
module fp8_normalize #(
    parameter int EXP_W  = 4,
    parameter int FRAC_W = 3,
    parameter int IN_W   = 8      // must be >= FRAC_W + 3
) (
    input  logic                    in_sign,
    input  logic signed [EXP_W+1:0] in_exp,
    input  logic        [IN_W-1:0]  in_man,
    output logic                    out_sign,
    output logic        [EXP_W-1:0] out_exp,
    output logic        [FRAC_W-1:0] out_man,
    output logic                    ovf,
    output logic                    unf
);

    localparam int LZW = $clog2(IN_W + 1);
    localparam int EW  = EXP_W + 3;                       // internal signed exponent width
    localparam logic signed [EW-1:0] EXP_MAX = EW'((1 << EXP_W) - 2);   // largest finite exponent

    logic inex;

    // ---- leading-zero count ----
    logic [LZW-1:0] lz;
    logic           is_zero;

    always_comb begin
        lz = LZW'(IN_W);
        for (int i = 0; i < IN_W; i++) begin
            if (in_man[i]) lz = LZW'(IN_W - 1 - i);
        end
    end

    assign is_zero = (in_man == '0);

    // ---- normalize ----
    logic [IN_W-1:0]        shifted;
    logic signed [EW-1:0]   lz_s, exp_norm, rs_s;
    logic                   is_sub;
    logic [LZW-1:0]         rs_c;
    logic [IN_W-1:0]        full, lost_mask;
    logic                   sticky_sub;

    assign shifted  = in_man << lz;
    assign lz_s     = {{(EW-LZW){1'b0}}, lz};
    assign exp_norm = EW'(in_exp) + EW'(1) - lz_s;
    assign is_sub   = (exp_norm <= EW'(0));
    assign rs_s     = EW'(1) - exp_norm;                  // right-shift needed for subnormal

    always_comb begin
        if (!is_sub)                          rs_c = '0;
        else if (rs_s >= EW'(IN_W))           rs_c = LZW'(IN_W);
        else                                  rs_c = rs_s[LZW-1:0];
    end

    assign full       = is_sub ? (shifted >> rs_c) : shifted;
    assign lost_mask  = ~({IN_W{1'b1}} << rs_c);
    assign sticky_sub = is_sub & (|(shifted & lost_mask));

    // ---- round to nearest even ----
    logic [FRAC_W:0]   sig;
    logic              guard, sticky, inc;
    logic [FRAC_W+1:0] sig_r;

    assign sig    = full[IN_W-1 -: FRAC_W+1];
    assign guard  = full[IN_W-FRAC_W-2];
    assign sticky = (|full[IN_W-FRAC_W-3:0]) | sticky_sub;
    assign inc    = guard & (sticky | sig[0]);
    assign sig_r  = {1'b0, sig} + (FRAC_W+2)'(inc);

    // underflow: tiny (subnormal range) and inexact
    assign unf = is_sub & inex;

    // ---- pack ----
    logic signed [EW-1:0] exp_f;

    always_comb begin
        out_sign = in_sign;
        out_exp  = '0;
        out_man  = '0;
        ovf = 1'b0;
        inex  = 1'b0;
        exp_f    = '0;

        if (is_zero) begin
            out_sign = 1'b0;
        end else begin
            inex = guard | sticky;
            if (is_sub) begin
                // subnormal: exp field 0, unless rounding carries into the hidden bit
                out_exp = sig_r[FRAC_W] ? EXP_W'(1) : '0;
                out_man = sig_r[FRAC_W-1:0];
            end else begin
                exp_f = exp_norm + EW'(sig_r[FRAC_W+1]);
                if (exp_f > EXP_MAX) begin
                    out_exp  = EXP_W'((1 << EXP_W) - 2);
                    out_man  = '1;
                    ovf = 1'b1;
                    inex  = 1'b1;
                end else begin
                    out_exp = exp_f[EXP_W-1:0];
                    out_man = sig_r[FRAC_W-1:0];
                end
            end
        end
    end

endmodule
