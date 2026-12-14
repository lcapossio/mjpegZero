// SPDX-License-Identifier: Apache-2.0
// Commons Clause v1.0 applies — commercial use requires written permission. Contact: hello@bard0.com
// Copyright (c) 2026 Leonardo Capossio — bard0 design
//
// ============================================================================
// 1D 8-point Forward DCT (Scaled Fixed-Point)
// ============================================================================
// Matrix-multiply DCT with even/odd decomposition:
//   C[k] = sum_{n=0}^{7} x[n] * c[k][n]
// Every row of the 13-bit cosine table is exactly symmetric (k even) or
// antisymmetric (k odd) about its centre, c[k][7-n] = (-1)^k * c[k][n], so
//   C[k] = sum_{n=0}^{3} c[k][n] * (x[n] + (-1)^k * x[7-n])
// is an integer identity: 4 multiplies per coefficient instead of 8, with
// results bit-identical to the full 8-tap product.
//
// Input:  8 samples, 12-bit signed (11-bit + sign), presented serially
// Output: 8 DCT coefficients, 16-bit signed, presented serially
//
// Pipeline: accepts one 8-sample row per 8 clocks, outputs one row per 8 clocks
// Latency: 4 clock cycles from the row snapshot to its first output
//
// DSP48E1 mapping: x[n] / x[7-n] snapshots -> D / A registers, the +/- is the
// pre-adder (ADREG, chosen per cycle by k parity), coefficient -> B register,
// product -> MREG. Keep that structure (no clock enables on the pre-add,
// coefficient and product registers, a dedicated parity register) or the
// synthesis tool falls back to fabric adders and duplicates the snapshot.
// ============================================================================

module dct_1d (
    input  wire        clk,
    input  wire        rst_n,

    // Input: one sample per clock, 8 samples = one row
    input  wire        in_valid,
    input  wire signed [11:0] in_data,   // 12-bit signed input sample
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire        in_last,          // High on 8th sample of row (unused: boundary tracked by in_cnt)
    /* verilator lint_on UNUSEDSIGNAL */

    // Output: one coefficient per clock, 8 coefficients = one row
    output reg         out_valid,
    output reg  signed [15:0] out_data,  // 16-bit signed DCT coefficient
    output reg         out_last          // High on 8th coefficient
);

    // ========================================================================
    // Input collection - gather 8 samples into registers
    // ========================================================================
    reg signed [11:0] x [0:7];
    reg [2:0] in_cnt;
    reg       in_row_ready;

    always @(posedge clk) begin
        if (!rst_n) begin
            in_cnt <= 3'd0;
            in_row_ready <= 1'b0;
        end else begin
            in_row_ready <= 1'b0;
            if (in_valid) begin
                x[in_cnt] <= in_data;
                if (in_cnt == 3'd7) begin
                    in_cnt <= 3'd0;
                    in_row_ready <= 1'b1;
                end else begin
                    in_cnt <= in_cnt + 3'd1;
                end
            end
        end
    end

    // Snapshot the butterfly operands when a row is complete, so the next
    // row's samples can arrive back-to-back into x[] while this row computes.
    reg signed [11:0] d_snap [0:3];   // x[n]
    reg signed [11:0] a_snap [0:3];   // x[7-n]
    integer m;
    always @(posedge clk) begin
        if (in_row_ready) begin
            for (m = 0; m < 4; m = m + 1) begin
                d_snap[m] <= x[m];
                a_snap[m] <= x[7-m];
            end
        end
    end

    // ========================================================================
    // Cosine coefficient ROM (8x8 matrix, 13-bit signed values)
    // Row k, column n: round(alpha(k) * cos((2n+1)*k*pi/16) * 4096)
    // alpha(0) = 1/sqrt(8), alpha(k) = sqrt(2/8) for k>0
    // These match the DCT_MATRIX from Python scaled by 2^12. Only columns 0..3
    // are read (the even/odd identity above supplies columns 4..7); the full
    // table is kept so the symmetry is visible.
    // ========================================================================
    reg signed [12:0] cos_rom [0:63];

    initial begin
        // Row 0: alpha(0) * cos(0) = 1/sqrt(8) * 4096 = 1448.15 -> 1448
        cos_rom[ 0] = 13'd1448; cos_rom[ 1] = 13'd1448; cos_rom[ 2] = 13'd1448; cos_rom[ 3] = 13'd1448;
        cos_rom[ 4] = 13'd1448; cos_rom[ 5] = 13'd1448; cos_rom[ 6] = 13'd1448; cos_rom[ 7] = 13'd1448;
        // Row 1
        cos_rom[ 8] = 13'd2009; cos_rom[ 9] = 13'd1703; cos_rom[10] = 13'd1138; cos_rom[11] = 13'd400;
        cos_rom[12] = -13'd400; cos_rom[13] = -13'd1138; cos_rom[14] = -13'd1703; cos_rom[15] = -13'd2009;
        // Row 2
        cos_rom[16] = 13'd1892; cos_rom[17] = 13'd784;  cos_rom[18] = -13'd784;  cos_rom[19] = -13'd1892;
        cos_rom[20] = -13'd1892; cos_rom[21] = -13'd784; cos_rom[22] = 13'd784;   cos_rom[23] = 13'd1892;
        // Row 3
        cos_rom[24] = 13'd1703; cos_rom[25] = -13'd400;  cos_rom[26] = -13'd2009; cos_rom[27] = -13'd1138;
        cos_rom[28] = 13'd1138; cos_rom[29] = 13'd2009;  cos_rom[30] = 13'd400;   cos_rom[31] = -13'd1703;
        // Row 4
        cos_rom[32] = 13'd1448; cos_rom[33] = -13'd1448; cos_rom[34] = -13'd1448; cos_rom[35] = 13'd1448;
        cos_rom[36] = 13'd1448; cos_rom[37] = -13'd1448; cos_rom[38] = -13'd1448; cos_rom[39] = 13'd1448;
        // Row 5
        cos_rom[40] = 13'd1138; cos_rom[41] = -13'd2009; cos_rom[42] = 13'd400;   cos_rom[43] = 13'd1703;
        cos_rom[44] = -13'd1703; cos_rom[45] = -13'd400; cos_rom[46] = 13'd2009;  cos_rom[47] = -13'd1138;
        // Row 6
        cos_rom[48] = 13'd784;  cos_rom[49] = -13'd1892; cos_rom[50] = 13'd1892;  cos_rom[51] = -13'd784;
        cos_rom[52] = -13'd784; cos_rom[53] = 13'd1892;  cos_rom[54] = -13'd1892; cos_rom[55] = 13'd784;
        // Row 7
        cos_rom[56] = 13'd400;  cos_rom[57] = -13'd1138; cos_rom[58] = 13'd1703;  cos_rom[59] = -13'd2009;
        cos_rom[60] = 13'd2009; cos_rom[61] = -13'd1703; cos_rom[62] = 13'd1138;  cos_rom[63] = -13'd400;
    end

    // ========================================================================
    // Output coefficient sequencer: k = 0..7, one per clock after a snapshot
    // ========================================================================
    reg [2:0] calc_k;         // Current output coefficient index
    reg       calc_active;

    always @(posedge clk) begin
        if (!rst_n) begin
            calc_k      <= 3'd0;
            calc_active <= 1'b0;
        end else begin
            if (in_row_ready) begin
                calc_k <= 3'd0;
                calc_active <= 1'b1;
            end else if (calc_active) begin
                if (calc_k == 3'd7)
                    calc_active <= 1'b0;
                else
                    calc_k <= calc_k + 3'd1;
            end
        end
    end

    // k parity (= calc_k[0]) as its own register: it drives the DSP pre-adder
    // add/subtract select (INMODE), which wants a dedicated register.
    reg sub_r;
    always @(posedge clk) begin
        if (!rst_n)            sub_r <= 1'b0;
        else if (in_row_ready) sub_r <= 1'b0;
        else if (calc_active)  sub_r <= ~sub_r;
    end

    // ========================================================================
    // Datapath
    //   stage 1: ad[n]   = x[n] +/- x[7-n]   (13 bits), coef[n] = c[k][n]
    //   stage 2: prod[n] = ad[n] * coef[n]   (26 bits)
    //   stage 3: pairwise sums               (27 bits)
    //   output : (sum + 2^11) >>> 12, rounded and truncated to 16 bits
    // Widths match the original 8-tap tree (a 28-bit total), so the rounding
    // and truncation are identical.
    // ========================================================================
    reg signed [12:0] ad   [0:3];
    reg signed [12:0] coef [0:3];
    reg signed [25:0] prod [0:3];
    reg signed [26:0] sum_01, sum_23;

    reg p1_valid, p2_valid, p3_valid;
    reg p1_last,  p2_last,  p3_last;

    integer n;
    always @(posedge clk) begin
        // Constant column indices: Vivado xsim misreads a bit-slice of the
        // integer loop variable inside the index concatenation
        coef[0] <= cos_rom[{calc_k, 3'd0}];
        coef[1] <= cos_rom[{calc_k, 3'd1}];
        coef[2] <= cos_rom[{calc_k, 3'd2}];
        coef[3] <= cos_rom[{calc_k, 3'd3}];
        for (n = 0; n < 4; n = n + 1) begin
            if (sub_r) ad[n] <= d_snap[n] - a_snap[n];
            else       ad[n] <= d_snap[n] + a_snap[n];
            prod[n] <= ad[n] * coef[n];
        end
        if (p2_valid) begin
            sum_01 <= prod[0] + prod[1];
            sum_23 <= prod[2] + prod[3];
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            p1_valid  <= 1'b0;
            p2_valid  <= 1'b0;
            p3_valid  <= 1'b0;
            p1_last   <= 1'b0;
            p2_last   <= 1'b0;
            p3_last   <= 1'b0;
            out_valid <= 1'b0;
            out_last  <= 1'b0;
            out_data  <= 16'd0;
        end else begin
            p1_valid  <= calc_active;
            p1_last   <= calc_active && (calc_k == 3'd7);
            p2_valid  <= p1_valid;
            p2_last   <= p1_last;
            p3_valid  <= p2_valid;
            p3_last   <= p2_last;
            out_valid <= p3_valid;
            out_last  <= p3_last;
            if (p3_valid) begin
                // Scale: divide by 2^12 with rounding (add 2^11 first).
                // All operands are signed → >>> is arithmetic right shift.
                /* verilator lint_off WIDTHTRUNC */
                out_data <= (sum_01 + sum_23 + 28'sd2048) >>> 12;  // intentional 28→16 truncation
                /* verilator lint_on WIDTHTRUNC */
            end
        end
    end

endmodule
