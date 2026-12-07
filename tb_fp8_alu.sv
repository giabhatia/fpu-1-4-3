// ============================================================================
// tb_fp8_alu.sv : self-checking testbench for the 1:4:3 FPU (module fp8_alu)
//
// Format: S | EEEE | MMM, bias 7.   Examples: 1.0 = 8'h38, 2.0 = 8'h40
// Ops   : 00 add, 01 sub, 10 mul, 11 div
//
// Run (Verilator 5+):
//   verilator --binary --timing --trace -Wno-fatal --top-module tb_fp8_alu \
//     fp_unpack_specialcases_normalize.sv fp_addsub.sv fp_mult.sv fp_div.sv \
//     fp_top.sv tb_fp8_alu.sv
//   ./obj_dir/Vtb_fp8_alu
//   gtkwave fp8_alu.vcd
// ============================================================================
`timescale 1ns/1ps

module tb_fp8_alu;

  // ---------------- DUT connections ----------------
  logic       clk, rst_n, start;
  logic [7:0] opa, opb;
  logic [1:0] op;
  logic       busy, valid_out;
  logic [7:0] fpout;
  logic       overflow, underflow, invalid;

  fp8_alu dut (
    .clk(clk), .rst_n(rst_n), .start(start),
    .opa(opa), .opb(opb), .op(op),
    .busy(busy), .valid_out(valid_out), .fpout(fpout),
    .overflow(overflow), .underflow(underflow), .invalid(invalid)
  );

  // ---------------- clock: 10 ns period ----------------
  initial clk = 1'b0;
  always #5 clk = ~clk;

  // ---------------- extra signals just for GTKWave ----------------
  // test_num : which test is running (add it to the wave window)
  // exp_fpout: the value we EXPECT, so the screenshot shows expected vs actual
  integer     test_num;
  logic [7:0] exp_fpout;
  integer     pass_count, fail_count;

  // ---------------- helper: run one operation ----------------
  // Apply inputs, pulse start for one cycle, then sample on the cycle
  // valid_out is high (the cycle after start).
  task run_op(input [7:0] a, input [7:0] b, input [1:0] o);
    begin
      @(negedge clk);
      opa = a; opb = b; op = o; start = 1'b1;
      @(negedge clk);
      start = 1'b0;               // valid_out is high now, sample outputs
    end
  endtask

  task idle_cycle;
    begin
      @(negedge clk);
    end
  endtask

  // ---------------- check 1: exact result + exact flags ----------------
  task check_exact(input [7:0] a, input [7:0] b, input [1:0] o,
                   input [7:0] exp_res,
                   input exp_ovf, input exp_unf, input exp_inv);
    begin
      test_num  = test_num + 1;
      exp_fpout = exp_res;
      run_op(a, b, o);
      if (valid_out === 1'b1 && fpout === exp_res &&
          overflow === exp_ovf && underflow === exp_unf && invalid === exp_inv) begin
        pass_count = pass_count + 1;
        $display("PASS #%0d  op=%b  a=%h b=%h -> %h  (ovf=%b unf=%b inv=%b)",
                 test_num, o, a, b, fpout, overflow, underflow, invalid);
      end else begin
        fail_count = fail_count + 1;
        $display("FAIL #%0d  op=%b  a=%h b=%h -> got %h (ovf=%b unf=%b inv=%b valid=%b), expected %h (ovf=%b unf=%b inv=%b)",
                 test_num, o, a, b, fpout, overflow, underflow, invalid, valid_out,
                 exp_res, exp_ovf, exp_unf, exp_inv);
      end
      idle_cycle;
    end
  endtask

  // ---------------- check 2: result must be the quiet NaN (8'h7C) ----
  // fp8_special_encode always outputs 0_1111_100 for NaN. The invalid flag is
  // 1 for invalid operations (inf-inf, 0*inf, 0/0) and signaling NaNs, but 0
  // when a quiet NaN just passes through.
  task check_nan(input [7:0] a, input [7:0] b, input [1:0] o, input exp_inv);
    begin
      test_num  = test_num + 1;
      exp_fpout = 8'h7C;
      run_op(a, b, o);
      if (valid_out === 1'b1 && fpout === 8'h7C &&
          overflow === 1'b0 && underflow === 1'b0 && invalid === exp_inv) begin
        pass_count = pass_count + 1;
        $display("PASS #%0d  op=%b  a=%h b=%h -> NaN %h (invalid=%b)", test_num, o, a, b, fpout, invalid);
      end else begin
        fail_count = fail_count + 1;
        $display("FAIL #%0d  op=%b  a=%h b=%h -> got %h invalid=%b, expected 7c invalid=%b",
                 test_num, o, a, b, fpout, invalid, exp_inv);
      end
      idle_cycle;
    end
  endtask

  // ---------------- main test sequence ----------------
  initial begin
    $dumpfile("fp8_alu.vcd");
    $dumpvars(0, tb_fp8_alu);

    test_num = 0; pass_count = 0; fail_count = 0;
    exp_fpout = 8'h00;
    start = 1'b0; opa = 8'h00; opb = 8'h00; op = 2'b00;

    // reset
    rst_n = 1'b0;
    repeat (3) @(negedge clk);
    rst_n = 1'b1;
    idle_cycle;

    $display("=== ADD (op=00) ===");
    check_exact(8'h38, 8'h38, 2'b00, 8'h40, 0, 0, 0);  // 1.0 + 1.0 = 2.0
    check_exact(8'h3C, 8'h40, 2'b00, 8'h46, 0, 0, 0);  // 1.5 + 2.0 = 3.5
    check_exact(8'h3C, 8'h30, 2'b00, 8'h40, 0, 0, 0);  // 1.5 + 0.5 = 2.0
    check_exact(8'h00, 8'h3C, 2'b00, 8'h3C, 0, 0, 0);  // 0 + 1.5 = 1.5
    check_exact(8'hB8, 8'h38, 2'b00, 8'h00, 0, 0, 0);  // -1.0 + 1.0 = +0
    check_exact(8'h01, 8'h01, 2'b00, 8'h02, 0, 0, 0);  // denormal + denormal = denormal

    $display("=== SUB (op=01) ===");
    check_exact(8'h40, 8'h38, 2'b01, 8'h38, 0, 0, 0);  // 2.0 - 1.0 = 1.0
    check_exact(8'h38, 8'h40, 2'b01, 8'hB8, 0, 0, 0);  // 1.0 - 2.0 = -1.0
    check_exact(8'h38, 8'h38, 2'b01, 8'h00, 0, 0, 0);  // 1.0 - 1.0 = +0

    $display("=== MUL (op=10) ===");
    check_exact(8'h3C, 8'h40, 2'b10, 8'h44, 0, 0, 0);  // 1.5 * 2.0 = 3.0
    check_exact(8'h40, 8'h40, 2'b10, 8'h48, 0, 0, 0);  // 2.0 * 2.0 = 4.0
    check_exact(8'hB8, 8'h3C, 2'b10, 8'hBC, 0, 0, 0);  // -1.0 * 1.5 = -1.5
    check_exact(8'h3C, 8'h3C, 2'b10, 8'h41, 0, 0, 0);  // 1.5 * 1.5 = 2.25
    check_exact(8'h00, 8'h3C, 2'b10, 8'h00, 0, 0, 0);  // 0 * 1.5 = 0

    $display("=== DIV (op=11) ===");
    check_exact(8'h44, 8'h3C, 2'b11, 8'h40, 0, 0, 0);  // 3.0 / 1.5 = 2.0
    check_exact(8'h38, 8'h40, 2'b11, 8'h30, 0, 0, 0);  // 1.0 / 2.0 = 0.5
    check_exact(8'h38, 8'h48, 2'b11, 8'h28, 0, 0, 0);  // 1.0 / 4.0 = 0.25
    // 1.0/1.5 = 0.6667 -> exact 1.0101.. x 2^-1. Your normalizer ROUNDS TO NEAREST EVEN,
    // so mantissa .333 rounds up to .011 -> 8'h33. (Truncation would give 8'h32.)
    check_exact(8'h38, 8'h3C, 2'b11, 8'h33, 0, 0, 0);

    $display("=== OVERFLOW / UNDERFLOW ===");
    // overflow saturates to the max finite value 0_1110_111 = 8'h77 (not infinity)
    check_exact(8'h77, 8'h77, 2'b00, 8'h77, 1, 0, 0);  // 240 + 240 overflows
    check_exact(8'h77, 8'h40, 2'b10, 8'h77, 1, 0, 0);  // 240 * 2.0 overflows
    // underflow = tiny AND inexact. 2^-6*1.125 * 0.5 -> subnormal 8'h04, rounding lost a bit
    check_exact(8'h09, 8'h30, 2'b10, 8'h04, 0, 1, 0);
    // exactly representable subnormal result does NOT raise underflow
    check_exact(8'h08, 8'h30, 2'b10, 8'h04, 0, 0, 0);  // 2^-6 * 0.5 = 2^-7, exact

    $display("=== SPECIAL CASES ===");
    check_exact(8'h78, 8'h38, 2'b00, 8'h78, 0, 0, 0);  // inf + 1.0 = inf
    check_exact(8'h38, 8'h78, 2'b11, 8'h00, 0, 0, 0);  // 1.0 / inf = 0
    // 1.0 / 0 returns inf. As written, divide-by-zero does NOT set invalid.
    // Your Check-In 2 says it should. Change the last 0 to 1 if you fix the RTL.
    check_exact(8'h38, 8'h00, 2'b11, 8'h78, 0, 0, 0);
    check_nan  (8'h00, 8'h00, 2'b11, 1);               // 0 / 0     = NaN, invalid
    check_nan  (8'h78, 8'h78, 2'b01, 1);               // inf - inf = NaN, invalid
    check_nan  (8'h00, 8'h78, 2'b10, 1);               // 0 * inf   = NaN, invalid
    check_nan  (8'h7F, 8'h38, 2'b00, 0);               // quiet NaN + 1.0 = NaN, no flag
    check_nan  (8'h79, 8'h38, 2'b00, 1);               // signaling NaN + 1.0 = NaN, invalid

    // ---------------- summary ----------------
    $display("");
    $display("==========================================");
    $display(" RESULT: %0d / %0d tests passed", pass_count, pass_count + fail_count);
    if (fail_count == 0) $display(" ALL TESTS PASSED");
    else                 $display(" %0d TEST(S) FAILED", fail_count);
    $display("==========================================");

    repeat (3) @(negedge clk);
    $finish;
  end

  // safety net so a hung sim never runs forever
  initial begin
    #100000;
    $display("TIMEOUT");
    $finish;
  end

endmodule
