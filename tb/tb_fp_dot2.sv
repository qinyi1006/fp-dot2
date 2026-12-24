// A transaction is checked at the receiving register's edge, before NBA updates.
// With three pipeline registers an input sampled at N is checked at N+3.
`timescale 1ns/1ps
`default_nettype none
module tb_fp_dot2 #(
    parameter integer LATENCY = 1,
    parameter integer PRENORM = 0,
    parameter integer EXTRA_BITS = 0
);
    bit clk, rst_n, in_valid, fmt_bf16;
    logic [15:0] a, b, c, d;
    wire out_valid;
    wire [31:0] res;
    fp_dot2
`ifndef GATE_LEVEL
      #(.STAGES(LATENCY),.PRENORM(PRENORM),.EXTRA_BITS(EXTRA_BITS))
`endif
    dut (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .fmt_bf16(fmt_bf16),
        .a(a), .b(b), .c(c), .d(d), .out_valid(out_valid), .res(res)
    );
    always #5 clk = !clk;

    // Use one slot per cycle (including bubbles) to detect early/late outputs.
    bit [LATENCY-1:0] valid_q;
    bit fmt_q [0:LATENCY-1];
    logic [63:0] abcd_q [0:LATENCY-1];
    logic [31:0] gold_q [0:LATENCY-1], gold;
    integer line_q [0:LATENCY-1], line_id;
    localparam integer LAST = LATENCY-1;

    integer cycles = 0, max_cycles, checked = 0, protocol_checked = 0;
    integer canceled = 0, switches = 0, run = 0, longest = 0;
    bit previous_fmt;
    // Coverage is collected on checked file transactions only. Protocol
    // preamble, squashed requests and idle cycles are excluded.
    bit seen [0:1][0:1295];          // 6^4
    bit seen_signed [0:1][0:20735];  // (6*2)^4
    integer class_hits [0:1], signed_hits [0:1];
    integer results [0:1][0:8], format_count [0:1], categories [0:15];

    function automatic integer fp_class(input bit bf, input logic [15:0] x);
        bit exp0, exp1, frac0, quiet;
        begin
            exp0 = bf ? !(|x[14:7]) : !(|x[14:10]);
            exp1 = bf ? (&x[14:7]) : (&x[14:10]);
            frac0 = bf ? !(|x[6:0]) : !(|x[9:0]);
            quiet = bf ? x[6] : x[9];
            if (exp0)      fp_class = frac0 ? 0 : 1; // zero, subnormal
            else if (!exp1) fp_class = 2;             // normal
            else if (frac0) fp_class = 3;             // infinity
            else            fp_class = quiet ? 4 : 5; // qNaN, sNaN
        end
    endfunction

    task automatic sample_coverage(input bit bf, input logic [63:0] words,
                                   input logic [31:0] r);
        integer j, k, idx, sidx, kind;
        logic [15:0] operand;
        begin
            idx = 0;
            sidx = 0;
            for (j=3; j>=0; j=j-1) begin
                operand = words[j*16 +: 16];
                k = fp_class(bf,operand);
                idx = idx*6 + k;
                sidx = sidx*12 + k + (operand[15] ? 6 : 0);
            end
            if (!seen[bf][idx]) class_hits[bf] = class_hits[bf]+1;
            if (!seen_signed[bf][sidx]) signed_hits[bf] = signed_hits[bf]+1;
            seen[bf][idx] = 1;
            seen_signed[bf][sidx] = 1;
            if (r[30:23] == 0)          kind = (|r[22:0]) ? 2 : 0;
            else if (r[30:23] != 8'hff) kind = 4;
            else                        kind = (|r[22:0]) ? 8 : 6;
            if (r[31] && kind != 8) kind = kind+1;
            results[bf][kind] = results[bf][kind]+1;
            format_count[bf] = format_count[bf]+1;
            if (run > 0 && previous_fmt != bf) switches = switches+1;
            previous_fmt = bf;
            run = run+1;
            if (run > longest) longest = run;
        end
    endtask

    always @(posedge clk) begin : scoreboard
        integer i;
        cycles = cycles+1;
        if (cycles > max_cycles) $fatal(1,"Timeout after %0d cycles",max_cycles);
        // First posedge is the initial synchronous reset, outputs undefined.
        if (cycles > 1 && out_valid !== valid_q[LAST])
            $fatal(1,"Cycle %0d out_valid=%b expected=%b line=%0d",
                   cycles,out_valid,valid_q[LAST],line_q[LAST]);
        if (valid_q[LAST]) begin
            if (res !== gold_q[LAST])
                $fatal(1,"Cycle %0d line %0d fmt=%b abcd=%016h expected=%08h got=%08h",
                       cycles,line_q[LAST],fmt_q[LAST],abcd_q[LAST],gold_q[LAST],res);
            if (line_q[LAST] > 0) begin
                checked = checked+1;
                sample_coverage(fmt_q[LAST],abcd_q[LAST],res);
            end else protocol_checked = protocol_checked+1;
        end else run = 0;
        if (!rst_n) begin
            for (i=0; i<LAST; i=i+1)
                if (valid_q[i]) canceled = canceled+1;
            valid_q = '0;
        end else begin
            for (i=LAST; i>0; i=i-1) begin
                valid_q[i] = valid_q[i-1];
                abcd_q[i] = abcd_q[i-1];
                fmt_q[i] = fmt_q[i-1];
                gold_q[i] = gold_q[i-1];
                line_q[i] = line_q[i-1];
            end
            valid_q[0] = in_valid;
            abcd_q[0] = {a,b,c,d};
            fmt_q[0] = fmt_bf16;
            gold_q[0] = gold;
            line_q[0] = line_id;
        end
    end

    // Drive at falling edges, except for the initial reset at time zero.
    task automatic drive(input bit nreset, input bit valid, input bit bf,
                         input logic [63:0] words, input logic [31:0] expected,
                         input integer number);
        begin
            rst_n = nreset;
            in_valid = valid;
            fmt_bf16 = bf;
            {a,b,c,d} = words;
            gold = expected;
            line_id = number;
            @(negedge clk);
        end
    endtask

    task automatic bubble;
        drive(1,0,0,'1,'0,0);
    endtask

    initial begin : test
        string filename;
`ifdef __ICARUS__
        // Icarus 12 requires a packed reg as the destination of $fgets.
        reg [1023:0] row;
`else
        string row;
`endif
        logic [31:0] f, aa, bb, cc, dd, expected;
        integer fd, fields, category, n, n_expected, i, j;
        bit continuous;
        logic [7:0] extra;
        if (LATENCY < 1 || LATENCY > 3 || PRENORM < 0 || PRENORM > 1 ||
            EXTRA_BITS < 0 || EXTRA_BITS > 20) $fatal(1,"Invalid DUT parameters");
        $display("CONFIG stages=%0d prenorm=%0d extra_bits=%0d",LATENCY,PRENORM,EXTRA_BITS);
        if (!$value$plusargs("VECTORS=%s",filename)) $fatal(1,"Missing +VECTORS=path");
        if (!$value$plusargs("MAX_CYCLES=%d",max_cycles)) max_cycles = 5000000;
        if (!$value$plusargs("EXPECT=%d",n_expected)) n_expected = -1;
        continuous = $test$plusargs("CONTINUOUS");
        fd = $fopen(filename,"r");
        if (fd == 0) $fatal(1,"Unable to open %s",filename);
        for (i=0; i<2; i=i+1) begin
            class_hits[i] = 0;
            signed_hits[i] = 0;
            format_count[i] = 0;
            for (j=0; j<9; j=j+1) results[i][j] = 0;
        end
        for (i=0; i<16; i=i+1) categories[i] = 0;
        // Reset while valid, reset with a full pipeline, immediate restart,
        // isolated bubbles, then adjacent formats and different results.
        drive(0,1,1,'1,'0,0);
        repeat (LATENCY) drive(1,1,0,64'h3c00_3c00_0000_0000,32'h3f800000,-1);
        drive(0,1,1,'1,'0,0);
        drive(1,1,1,64'h0001_3f80_0000_0000,32'h00010000,-2);
        bubble();
        drive(1,1,0,64'h3c00_3c00_3c00_3c00,32'h40000000,-3);
        drive(1,1,1,64'hbf80_3f80_0000_0000,32'hbf800000,-4);
        repeat (LATENCY+1) bubble();
        if (protocol_checked != 4 || canceled != LAST)
            $fatal(1,"Unexpected reset/preamble counts checked=%0d canceled=%0d",
                   protocol_checked,canceled);

        n = 0;
        while ($fgets(row,fd) != 0) begin
            fields = $sscanf(row,"%h %h %h %h %h %h %d %s",f,aa,bb,cc,dd,expected,category,extra);
            if (fields != 7 || f > 1 || aa > 65535 || bb > 65535 || cc > 65535 ||
                dd > 65535 || category < 0 || category > 15 ||
                (^{f,aa,bb,cc,dd,expected,category}) === 1'bx)
                $fatal(1,"Invalid vector line %0d in %s",n+1,filename);
            n = n+1;
            categories[category] = categories[category]+1;
            if (!continuous) begin
                if (n%13 == 0) bubble();
                if (n%257 == 0) repeat (LATENCY+1) bubble();
            end
            drive(1,1,f[0],{aa[15:0],bb[15:0],cc[15:0],dd[15:0]},expected,n);
        end
        if (!$feof(fd)) $fatal(1,"File read error near line %0d",n+1);
        $fclose(fd);
        repeat (LATENCY+2) bubble();
        if (n == 0 || checked != n || (n_expected >= 0 && n != n_expected))
            $fatal(1,"Vector counts read=%0d checked=%0d +EXPECT=%0d",n,checked,n_expected);
        if (continuous && longest != n) $fatal(1,"Unexpected bubble in continuous run");
        for (i=0; i<2; i=i+1) begin
            $display("FMT=%0d count=%0d class_cross=%0d/1296 signed_cross=%0d/20736",
                     i,format_count[i],class_hits[i],signed_hits[i]);
            $display("RESULT fmt=%0d +0=%0d -0=%0d +sub=%0d -sub=%0d +norm=%0d -norm=%0d +inf=%0d -inf=%0d nan=%0d",
                     i,results[i][0],results[i][1],results[i][2],results[i][3],
                     results[i][4],results[i][5],results[i][6],results[i][7],results[i][8]);
            if ($test$plusargs("FULL_COVERAGE") && signed_hits[i] != 20736)
                $fatal(1,"Incomplete signed class cross for fmt=%0d",i);
        end
        for (i=0; i<16; i=i+1)
            if (categories[i] != 0) $display("CATEGORY %0d count=%0d",i,categories[i]);
        $display("PROTOCOL checked=%0d canceled=%0d file_longest_burst=%0d file_adjacent_fmt_switches=%0d",
                 protocol_checked,canceled,longest,switches);
        $display("PASS checked=%0d cycles=%0d latency=%0d continuous=%0d",checked,cycles,LATENCY,continuous);
        $finish;
    end
endmodule
`default_nettype wire
