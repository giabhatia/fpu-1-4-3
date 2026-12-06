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

module fpu_div #(
    parameter int EXP_W  = 4,
    parameter int FRAC_W = 3
) (
    input  logic                    clk,
    input  logic                    rst_n,
    input  logic                    start,
    input  logic [EXP_W+FRAC_W:0]   a,          // dividend
    input  logic [EXP_W+FRAC_W:0]   b,          // divisor
    output logic                    busy,
    output logic                    valid_out,
    output logic [EXP_W+FRAC_W:0]   result,
    output logic                    overflow,
    output logic                    underflow,
    output logic                    invalid
);
    
 localparam int M    = FRAC_W + 1;                 // mantissa width incl. hidden 1
    localparam int BIAS = (1 << (EXP_W - 1)) - 1;     // 7
    localparam int EMAX = (1 << EXP_W) - 1;           // 15 (Inf / NaN exponent)
    localparam int EW   = EXP_W + 3;                  // wide signed exponent
    localparam int NQ   = M + 2;                      // quotient bits to generate

    // unpack
    logic                sign_a, sign_b, sign_r;
    logic [EXP_W-1:0]    exp_a, exp_b;
    logic [FRAC_W-1:0]   frac_a, frac_b;
    logic a_zero, b_zero, a_inf, b_inf, a_nan, b_nan;
 
    assign {sign_a, exp_a, frac_a} = a;
    assign {sign_b, exp_b, frac_b} = b;
    assign sign_r = sign_a ^ sign_b;
 
    assign a_zero = (exp_a == '0);
    assign b_zero = (exp_b == '0);
    assign a_inf  = (exp_a == '1) && (frac_a == '0);
    assign b_inf  = (exp_b == '1) && (frac_b == '0);
    assign a_nan  = (exp_a == '1) && (frac_a != '0);
    assign b_nan  = (exp_b == '1) && (frac_b != '0);
 
    localparam logic [EXP_W+FRAC_W:0] QNAN = {1'b0, {EXP_W{1'b1}}, 1'b1, {(FRAC_W-1){1'b0}}};
 
    logic                  special, spec_inv;
    logic [EXP_W+FRAC_W:0] spec_res;
 
    always_comb begin
        special  = 1'b1;
        spec_inv = 1'b0;
        spec_res = '0;
        if (a_nan || b_nan || (a_inf && b_inf)) begin
            spec_res = QNAN;
            spec_inv = 1'b1;
        end else if (b_zero) begin                        // divide by zero
            spec_res = a_zero ? QNAN : {sign_r, {EXP_W{1'b1}}, {FRAC_W{1'b0}}};
            spec_inv = 1'b1;
        end else if (a_inf) begin
            spec_res = {sign_r, {EXP_W{1'b1}}, {FRAC_W{1'b0}}};
        end else if (b_inf || a_zero) begin
            spec_res = {sign_r, {(EXP_W+FRAC_W){1'b0}}};
        end else begin
            special = 1'b0;
        end
    end
 
    // exponent subtract + bias add
    logic signed [EW-1:0] exp_init;
    assign exp_init = $signed({3'b000, exp_a}) - $signed({3'b000, exp_b}) + EW'(BIAS);
 
    // FSM + datapath registers
    typedef enum logic [1:0] {IDLE, DIV, ROUND, DONE} state_t;
    state_t state;
 
    logic                  sign_q;
    logic signed [EW-1:0]  exp_q;
    logic [M-1:0]          div_q;                  // divisor mantissa
    logic [M:0]            rem_q;                  // partial remainder (M+1 bits)
    logic [NQ-1:0]         quo_q;                  // quotient bits (integer bit first)
    logic                  rem_nz;                 // remainder != 0 after last step
    logic [$clog2(NQ+1)-1:0] cnt;
 
    // one restoring-division step
    logic         ge;
    logic [M:0]   rem_next;
    assign ge       = (rem_q >= {1'b0, div_q});
    assign rem_next = ge ? (rem_q - {1'b0, div_q}) : rem_q;
 
    assign busy      = (state != IDLE);
    assign valid_out = (state == DONE);
 
    // Normalize + round (combinational, used in ROUND state)
    // quo_q = floor( (mant_a / mant_b) * 2^(M+1) ),  ratio in (0.5, 2)
    logic signed [EW-1:0] exp_norm, exp_final;
    logic [M-1:0]         mant_norm;
    logic                 guard, sticky, round_up;
    logic [M:0]           mant_rnd;
 
    always_comb begin
        if (quo_q[M+1]) begin                    // ratio >= 1
            mant_norm = quo_q[M+1:2];
            guard     = quo_q[1];
            sticky    = quo_q[0] | rem_nz;
            exp_norm  = exp_q;
        end else begin                           // ratio < 1 -> shift left, exp - 1
            mant_norm = quo_q[M:1];
            guard     = quo_q[0];
            sticky    = rem_nz;
            exp_norm  = exp_q - EW'(1);
        end
 
        round_up = guard & (sticky | mant_norm[0]);
        mant_rnd = {1'b0, mant_norm} + (M+1)'(round_up);
 
        if (mant_rnd[M]) begin                   // carry out of rounding
            mant_rnd  = mant_rnd >> 1;
            exp_final = exp_norm + EW'(1);
        end else begin
            exp_final = exp_norm;
        end
    end
 
    logic [EXP_W+FRAC_W:0] res_c;
    logic                  ovf_c, unf_c;
 
    always_comb begin
        ovf_c = 1'b0;
        unf_c = 1'b0;
        if (exp_final >= EW'(EMAX)) begin
            res_c = {sign_q, {EXP_W{1'b1}}, {FRAC_W{1'b0}}};
            ovf_c = 1'b1;
        end else if (exp_final <= EW'(0)) begin
            res_c = {sign_q, {(EXP_W+FRAC_W){1'b0}}};
            unf_c = 1'b1;
        end else begin
            res_c = {sign_q, exp_final[EXP_W-1:0], mant_rnd[FRAC_W-1:0]};
        end
    end
 
    // FSM
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= IDLE;
            result    <= '0;
            overflow  <= 1'b0;
            underflow <= 1'b0;
            invalid   <= 1'b0;
            sign_q    <= 1'b0;
            exp_q     <= '0;
            div_q     <= '0;
            rem_q     <= '0;
            quo_q     <= '0;
            rem_nz    <= 1'b0;
            cnt       <= '0;
        end else begin
            case (state)
                IDLE: if (start) begin
                    overflow  <= 1'b0;
                    underflow <= 1'b0;
                    invalid   <= 1'b0;
                    if (special) begin
                        result  <= spec_res;
                        invalid <= spec_inv;
                        state   <= DONE;
                    end else begin
                        sign_q <= sign_r;
                        exp_q  <= exp_init;
                        div_q  <= {1'b1, frac_b};
                        rem_q  <= {1'b0, 1'b1, frac_a};     // start remainder = dividend mantissa
                        quo_q  <= '0;
                        cnt    <= NQ[$clog2(NQ+1)-1:0];
                        state  <= DIV;
                    end
                end
 
                DIV: begin
                    quo_q  <= {quo_q[NQ-2:0], ge};          // shift in quotient bit
                    rem_q  <= {rem_next[M-1:0], 1'b0};      // shift remainder left
                    rem_nz <= |rem_next;
                    cnt    <= cnt - 1'b1;
                    if (cnt == 1) state <= ROUND;
                end
 
                ROUND: begin
                    result    <= res_c;
                    overflow  <= ovf_c;
                    underflow <= unf_c;
                    state     <= DONE;
                end
 
                DONE: state <= IDLE;
            endcase
        end
    end
 
endmodule
