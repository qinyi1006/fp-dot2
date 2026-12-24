// Unconstrained combinational SAT miter. The specification uses a full
// shift/shift-back comparison, independent of the DUT's cascaded ORs.
module jam_proof #(
    parameter W = 38, D = 9, O = 38
) (
    input wire [W-1:0] x,
    input wire [D-1:0] distance,
    output wire mismatch
);
    wire [O-1:0] actual;
    dot2_shr_jam #(W,D,O) dut (x,distance,actual);
    wire [W-1:0] truncated = x >> distance;
    wire lost = (truncated << distance) != x;
    wire [O-1:0] expected = {truncated[O-1:1], truncated[0] | lost};
    assign mismatch = actual != expected;
endmodule
