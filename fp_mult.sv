module fp_mult (
        input logic sign_a, sign_b,
        input logic[3:0] exp_a, exp_b,
        input logic[3:0] frac_a, frac_b, //hidden bit + 3 stored bits
        input logic zero_a, zero_b, inf_a, inf_b, nan_a, nan_b,
        output logic sign_out,
        output logic[3:0] exp_out,
        output logic[3:0] man_out,
        output logic overflow, underflow, invalid
);

        logic[7:0] prod, norm;
        logic[3:0] ea, eb, lz, sh; //ea = exponent a, eb = exponent b, lz = leading zeros, sh = how far to shift right
        logic signed[6:0] e; // e = result exponent before any checks
        logic[11:0] wide, shifted, kept;

        always_comb begin
                //defaults so every output has a value
                exp_out = 4'b0000; man_out = 3'b000;
                overflow = 0; underflow = 0; invalid = 0;

                //1 - sign
                sign_out = sign_a ^ sign_b;

                //2 - subnormal inputs (exp = 0000) act like exponent 1
                ea = (exp_a == 4'b0000) ? 4'd1 : exp_a;
                eb = (exp_b == 4'b0000) ? 4'd1 : exp_b;

                //3 - multiply 4-bit fractions
                prod = frac_a * frac_b;

                //4 - count leading 0s of prod, then shift left
                lz = 0;
                for (int i=7; i>=0; i--)
                        if (prod[i] == 1'b0 && lz == (7-i)) lz = lz+1;
                norm = prod << lz;

                //5 - result exponent: ea + eb - bias(7) + 1 - lz
                e = $signed({3'b000, ea}) + $signed({3'b000, eb}) - 6 - $signed({3'b000, lz});

                //6 - prep for subnormal case: right right by (1-e)
                sh = 4'(1-e);
                wide = {norm, 4'b0000};
                shifted = wide >> sh;
                kept = {shifted[11:8], 8'b0} << sh; //shift back to check for lost bits

                //7 - pick result (highest priority 1st)
                if (nan_a || nan_b) begin
                        exp_out = 4'b1111; man_out = 3'b100; // quiet NaN
                end else if ((inf_a && zero_b) || (zero_a && inf_b)) begin
                        exp_out = 4'b1111; man_out = 3'b100; invalid = 1; //inf * 0
                end else if (inf_a || inf_b) begin
                        exp_out = 4'b1111; man_out = 3'b000; //infinity 
                end else if (zero_a || zero_b) begin
                        exp_out = 4'b0000; man_out = 3'b000; //zero
                end else if (e >= 15) begin
                        exp_out = 4'b1110; man_out = 3'b111; overflow = 1; //largest finite
                end else if (e <= 0) begin
                        exp_out = 4'b0000; man_out = shifted[10:8]; //subnormal or 0
                        underflow = (kept != wide); //only if bits were lost 
                end else begin
                        exp_out = e[3:0];
                        man_out = norm[6:4]; //truncate
                end
        end
        endmodule
          
