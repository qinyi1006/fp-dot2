`timescale 1ns/1ps
`default_nettype none

// Two-term fused dot product. fmt_bf16=0: binary16, 1: bfloat16.
// II=1. Input at N -> output after edge N+STAGES-1.
// Synchronous active-low reset invalidates the pipe. Data is don't-care
// when out_valid is low. No backpressure or exceptions output.
module fp_dot2 #(
    parameter integer STAGES = 1,    // 1..3, including the output register
    parameter integer PRENORM = 0,   // 1: normalize inputs before multiplying
    parameter integer EXTRA_BITS = 0 // 0..20: extra low bits for area experiments
) (
    input  wire clk, rst_n, in_valid, fmt_bf16,
    input  wire [15:0] a, b, c, d,
    output wire out_valid,
    output reg [31:0] res
);
    localparam EW = (PRENORM != 0) ? 10 : 9;
    localparam BIAS = (PRENORM != 0) ? 133 : 127;
    // F low positions include a jam bit. If any bit was lost, the
    // answer's leading bit is >= F+19 (normalized) or F+9 (raw).
    localparam F = ((PRENORM != 0) ? 6 : 16) + EXTRA_BITS;
    localparam PW = 22 + F;
    localparam W = PW + 1; // carry from adding products
    localparam integer MIN_POS = 2*BIAS + 20 + F - 126;
    localparam [9:0] FLOOR = MIN_POS[9:0];

    reg [STAGES-1:0] valid;
    always @(posedge clk)
        if (!rst_n) valid <= {STAGES{1'b0}};
        else valid <= (valid << 1) | {{(STAGES-1){1'b0}},in_valid};
    assign out_valid = valid[STAGES-1];

    // Stage 1: m * 2^(e - BIAS - 10), exact 11x11 products.
    wire [10:0] ma,mb,mc,md;
    wire [EW-2:0] ea,eb,ec,ed;
    wire za,zb,zc,zd, ia,ib,ic,id, na,nb,nc,nd;
    dot2_decode #(PRENORM) u_a(a[14:0],fmt_bf16,ma,ea,za,ia,na);
    dot2_decode #(PRENORM) u_b(b[14:0],fmt_bf16,mb,eb,zb,ib,nb);
    dot2_decode #(PRENORM) u_c(c[14:0],fmt_bf16,mc,ec,zc,ic,nc);
    dot2_decode #(PRENORM) u_d(d[14:0],fmt_bf16,md,ed,zd,id,nd);
    wire sign_ab = a[15] ^ b[15];
    wire sign_cd = c[15] ^ d[15];
    wire inf_ab = ia | ib;
    wire inf_cd = ic | id;
    wire invalid_op = (ia & zb) | (ib & za) | (ic & zd) | (id & zc)
                    | (inf_ab & inf_cd & (sign_ab ^ sign_cd));
    wire [21:0] mul_ab = ma * mb;
    wire [21:0] mul_cd = mc * md;
    // Keep zero from shifting out the nonzero product.
    wire [EW-1:0] exp_ab = (za | zb) ? {EW{1'b0}} : {1'b0,ea} + {1'b0,eb};
    wire [EW-1:0] exp_cd = (zc | zd) ? {EW{1'b0}} : {1'b0,ec} + {1'b0,ed};
    wire is_nan = na | nb | nc | nd | invalid_op;
    wire [21:0] p1,q1;
    wire [EW-1:0] ep1,eq1;
    wire sp1,sq1,nan1,inf1,si1;
    dot2_cut #(44+2*EW+5, STAGES == 3) u_cut1 (
        clk, {mul_ab,mul_cd,exp_ab,exp_cd,sign_ab,sign_cd,
              is_nan,inf_ab | inf_cd,inf_ab ? sign_ab : sign_cd},
        {p1,q1,ep1,eq1,sp1,sq1,nan1,inf1,si1}
    );

    // Stage 2: order by scale (not magnitude), align with sticky and
    // subtract in two's complement. A negative difference is possible.
    wire [EW:0] delta = {1'b0,ep1} - {1'b0,eq1};
    wire swap = delta[EW];
    wire [EW-1:0] gap = swap ? -delta[EW-1:0] : delta[EW-1:0];
    wire [21:0] hi = swap ? q1 : p1;
    wire [21:0] lo = swap ? p1 : q1;
    wire [PW-1:0] aligned;
    dot2_shr_jam #(PW,EW) u_align({lo,{F{1'b0}}},gap,aligned);
    wire sub = sp1 ^ sq1;
    wire [W:0] sum = {2'b0,hi,{F{1'b0}}}
                   + ({2'b0,aligned} ^ {(W+1){sub}})
                   + {{W{1'b0}},sub};
    wire neg = sum[W];
    wire [W-1:0] mag2;
    wire [EW-1:0] scale2;
    wire sign2,neg_zero2,nan2,inf2,si2;
    dot2_cut #(W+EW+5, STAGES >= 2) u_cut2 (
        clk, {neg ? -sum[W-1:0] : sum[W-1:0],swap ? eq1 : ep1,
              (swap ? sq1 : sp1) ^ neg,sp1 & sq1,nan1,inf1,si1},
        {mag2,scale2,sign2,neg_zero2,nan2,inf2,si2}
    );

    // Stage 3: choose a single extraction window, clamped at the
    // minimum normal exponent. Subnormals use this same rounding step.
    integer k;
    reg [5:0] top;
    always @* begin
        top = 0;
        for (k=0;k<W;k=k+1)
            if (mag2[k]) top = k[5:0];
    end
    wire [9:0] base = {{(10-EW){1'b0}},scale2};
    wire [9:0] pos = base + {4'b0,top};
    wire tiny = pos < FLOOR;
    wire [9:0] pivot = tiny ? FLOOR - base : {4'b0,top};
    wire [9:0] biased = tiny ? 10'd0 : pos - FLOOR + 10'd1;
    wire [24:0] window;
    dot2_shr_jam #(W+25,10,25) u_pack({mag2,25'b0},pivot,window);
    wire inc = window[1] & (window[2] | window[0]);
    // Increment exponent and fraction as one integer. This also handles
    // max subnormal -> min normal and the carry to infinity.
    wire [30:0] rounded = {biased[7:0],window[24:2]} + {30'b0,inc};
    always @(posedge clk) begin
        if (nan2)                 res <= 32'h7fc00000;
        else if (inf2)            res <= {si2,31'h7f800000};
        else if (mag2 == 0)       res <= {neg_zero2,31'b0};
        else if (biased >= 255)   res <= {sign2,31'h7f800000};
        else                      res <= {sign2,rounded};
    end
endmodule

// Static pipeline cut. Only valid bits need reset.
module dot2_cut #(
    parameter integer WIDTH = 1,
    parameter ENABLE = 1'b1
) (
    input wire clk,
    input wire [WIDTH-1:0] data,
    output wire [WIDTH-1:0] result
);
    reg [WIDTH-1:0] q;
    always @(posedge clk) q <= data;
    assign result = ENABLE ? q : data;
endmodule

module dot2_decode #(
    parameter integer PRENORM = 0
) (
    input wire [14:0] x,
    input wire bf,
    output wire [10:0] m,
    output wire [((PRENORM != 0) ? 8 : 7):0] e,
    output wire zero,inf,nan
);
    wire [9:0] frac = bf ? {x[6:0],3'b0} : x[9:0];
    wire [7:0] field = bf ? x[14:7] : {3'b0,x[14:10]};
    wire special = bf ? (&x[14:7]) : (&x[14:10]);
    wire hidden = |field;
    wire [10:0] sig = {hidden,frac};
    wire [7:0] scale = (hidden ? field : 8'd1) + (bf ? 8'd0 : 8'd112);
    assign zero = !(|x[14:0]);
    assign inf = special & !(|frac);
    assign nan = special & (|frac);
    generate if (PRENORM != 0) begin : g_pre
        integer i;
        reg [3:0] sh;
        always @* begin
            sh = 0;
            for (i=0;i<=10;i=i+1)
                if (sig[i]) sh = 4'd10 - i[3:0];
        end
        assign m = sig << sh;
        assign e = {1'b0,scale} + 9'd6 - {5'd0,sh};
    end else begin : g_raw
        assign m = sig;
        assign e = scale;
    end endgenerate
endmodule

// Right shift, collecting all discarded ones in bit zero. A saturated
// shift of any nonzero number returns 1, even for very large gaps.
module dot2_shr_jam #(
    parameter integer WIDTH = 38,
    parameter integer SW = 9,
    parameter integer OUT = WIDTH
) (
    input wire [WIDTH-1:0] x,
    input wire [SW-1:0] distance,
    output wire [OUT-1:0] y
);
    localparam N = (WIDTH > 64) ? 7 : 6;
    wire [WIDTH-1:0] layer [0:N] /* verilator split_var */;
    assign layer[0] = x;
    genvar j;
    generate for (j=0;j<N;j=j+1) begin : g_step
        localparam D = 1 << j;
        if (D < WIDTH-1) begin : g_shift
            assign layer[j+1] = distance[j] ?
                {{D{1'b0}},layer[j][WIDTH-1:D+1],|layer[j][D:0]} : layer[j];
        end else begin : g_all
            assign layer[j+1] = distance[j] ?
                {{(WIDTH-1){1'b0}},|layer[j]} : layer[j];
        end
    end endgenerate
    assign y = (|distance[SW-1:N]) ? {{(OUT-1){1'b0}},|x} : layer[N][OUT-1:0];
endmodule
`default_nettype wire
