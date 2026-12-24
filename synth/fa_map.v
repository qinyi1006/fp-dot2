// Nangate45 typical full adder. In Yosys $fa, X=carry and Y=sum.
(* techmap_celltype = "$fa" *)
module dot2_fa_map #(parameter WIDTH=1) (
    input [WIDTH-1:0] A, B, C, output [WIDTH-1:0] X, Y
);
    genvar i;
    generate for (i = 0; i < WIDTH; i = i+1) begin : g_fa
        FA_X1 u_fa(.A(A[i]), .B(B[i]), .CI(C[i]), .CO(X[i]), .S(Y[i]));
    end endgenerate
endmodule

// Prove the pin mapping against the logic functions in the Liberty file.
`ifdef CHECK_FA
module dot2_check_fa(input a, b, ci, output mismatch);
    wire co, sum;
    dot2_fa_map dut(.A(a), .B(b), .C(ci), .X(co), .Y(sum));
    assign mismatch = {co, sum} != ({1'b0, a} + {1'b0, b} + {1'b0, ci});
endmodule
`endif
