// fp_addsub.sv adder & subtractor for 1:4:3 fpu (with bias = 7)
// Takes already-unpacked operands and the hidden bit is supplied by the unpacker
module fp_addsub (
    input  logic       sa, sb,     // signs
    input  logic [3:0] ea, eb,        // exponents
    input  logic [3:0] fa, fb,        // {hidden, M[2:0]}

    output logic       res_sign,
    output logic [3:0] res_exp,
    output logic [7:0] res_sum        // {carry, hidden, M[2:0], G, R, S}
);

    // ---------- Swap so "large" has the bigger magnitude ----------
    logic a_ge_b;                     // 1 if |A| >= |B| and zero otherwise (read as a greater than b)
    assign a_ge_b = ({ea, fa[2:0]} >= {eb, fb[2:0]});  // concatenation: glues 4 bit exponent & 3 stored mantissa bits into one 7 bit number

    logic       s_l, s_s;             // sign of large operand, sign of small operand
    logic [3:0] e_l, e_s, f_l, f_s;   // exponent & fractions of large operand, exponent & fractions of small operand

    always_comb begin
        if (a_ge_b) begin             // calls previously defined if a is greater than b
            s_l = sa; e_l = ea; f_l = fa;
            s_s = sb; e_s = eb; f_s = fb;
        end else begin                // if b is greater than a
            s_l = sb; e_l = eb; f_l = fb;
            s_s = sa; e_s = ea; f_s = fa;
        end
    end

    // ---------- Exponent Difference ----------
    logic [3:0] exp_diff;
    assign exp_diff = e_l - e_s;

    // ---------- Right Shifter (guard/round/sticky) ----------
    logic [6:0]  f_l_ext, f_s_ext, f_s_shifted;  // large and small fractions extended to 7 bits, small fraction after the shift
    logic [21:0] wide;               // 22 bit scratch register used to do the shift without losing bits
    logic        sticky;

    assign f_l_ext = {f_l, 3'b000};  
    assign f_s_ext = {f_s, 3'b000};

    always_comb begin
        wide        = {f_s_ext, 15'b0} >> exp_diff;
        sticky      = |wide[14:0];
        f_s_shifted = {wide[21:16], wide[15] | sticky};
    end

    // ---------- Adder / Subtractor ----------
    logic       eff_sub;            // eff_sub is the operation on magnitudes, depends on the 2 signs whether to add or subtract
    logic [7:0] sum;
    assign eff_sub = s_l ^ s_s;

    always_comb begin
        if (eff_sub) sum = {1'b0, f_l_ext} - {1'b0, f_s_shifted};
        else         sum = {1'b0, f_l_ext} + {1'b0, f_s_shifted};
    end

    assign res_exp  = e_l;
    assign res_sum  = sum;
    assign res_sign = (sum == 8'd0) ? (s_l & s_s) : s_l;

endmodule
