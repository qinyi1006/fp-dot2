// Simulation only. Cross-check the vector file on an exact 2^-266 grid.
// The largest sum is < 2^257, so bits [522:0] and a sign bit suffice.
`timescale 1ns/1ps
`default_nettype none
package dot2_reference;
    typedef logic signed [523:0] grid_t;
    function automatic grid_t grid_product(input bit bf, input logic [15:0] x,y);
        integer ex, ey, offset, mx, my;
        grid_t prod;
        begin
            if (bf) begin
                ex = int'(x[14:7]);
                ey = int'(y[14:7]);
                mx = int'({ex!=0,x[6:0]});
                my = int'({ey!=0,y[6:0]});
                offset = -2;  // 266 - 2*(127+7)
            end else begin
                ex = int'(x[14:10]);
                ey = int'(y[14:10]);
                mx = int'({ex!=0,x[9:0]});
                my = int'({ey!=0,y[9:0]});
                offset = 216; // 266 - 2*(15+10)
            end
            if (ex == 0) ex = 1;
            if (ey == 0) ey = 1;
            prod = grid_t'(int'(mx * my)) <<< (offset + ex + ey);
            grid_product = (x[15]^y[15]) ? -prod : prod;
        end
    endfunction

    function automatic logic [31:0] reference(input bit bf, input logic [15:0] a,b,c,d);
        logic [14:0] inf,aa,bb,cc,dd;
        bit i1,i2,s1,s2,sgn;
        integer t, shift;
        grid_t total;
        logic [523:0] mag, half, rest;
        logic [24:0] units;
        logic [7:0] exp_field;
        begin
            inf = bf ? 15'h7f80 : 15'h7c00;
            aa=a[14:0]; bb=b[14:0]; cc=c[14:0]; dd=d[14:0];
            i1 = (aa==inf || bb==inf);
            i2 = (cc==inf || dd==inf);
            s1 = a[15]^b[15]; s2 = c[15]^d[15];
            if (aa>inf || bb>inf || cc>inf || dd>inf ||
                (i1 && (aa==0 || bb==0)) || (i2 && (cc==0 || dd==0)) ||
                (i1 && i2 && s1!=s2))
                reference = 32'h7fc00000;
            else if (i1 || i2)
                reference = {i1 ? s1 : s2,31'h7f800000};
            else begin
                total = grid_product(bf,a,b) + grid_product(bf,c,d);
                sgn = total==0 ? s1 && s2 : total[523];
                mag = sgn ? -total : total;
                // Floor exponent -126 corresponds to index 140.
                t = 522;
                while (t>140 && !mag[t]) t = t-1;
                shift = t-23;
                half = 524'd1 << (shift-1);
                rest = mag & ((half<<1)-1'b1);
                units = 25'(mag>>shift);
                if ((rest>half) || (rest==half && units[0])) units = units+1'b1;
                if (units[24]) begin
                    units = units>>1;
                    t = t+1;
                end
                exp_field = units[23] ? 8'(t-139) : 8'd0;
                if (t>393) reference = {sgn,31'h7f800000};
                else reference = {sgn,exp_field,units[22:0]};
            end
        end
    endfunction
endpackage

module check_vectors;
    import dot2_reference::*;
    integer fd, category, n, count, fields;
    string filename;
    bit bf;
    logic [15:0] a,b,c,d;
    logic [31:0] expected,actual;
    initial begin
        if (!$value$plusargs("VECTORS=%s",filename) || !$value$plusargs("EXPECT=%d",count))
            $fatal(1,"Require +VECTORS=file and +EXPECT=count");
        fd = $fopen(filename,"r");
        if (fd==0 || count<=0) $fatal(1,"File or count error");
        for (n=1;n<=count;n=n+1) begin
            fields = $fscanf(fd,"%h %h %h %h %h %h %d",bf,a,b,c,d,expected,category);
            if (fields!=7) $fatal(1,"Parse error at vector %0d",n);
            actual = reference(bf,a,b,c,d);
            if (actual!==expected)
                $fatal(1,"Vector %0d SV=%08h file=%08h",n,actual,expected);
        end
        $fclose(fd);
        $display("PASS SV 524-bit reference checked=%0d",count);
        $finish;
    end
endmodule
`default_nettype wire
