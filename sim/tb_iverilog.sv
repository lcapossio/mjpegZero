// SPDX-License-Identifier: Apache-2.0
// Commons Clause v1.0 applies — commercial use requires written permission. Contact: hello@bard0.com
// Copyright (c) 2026 Leonardo Capossio — bard0 design
//
// ============================================================================
// tb_iverilog.sv — CI-friendly testbench for iverilog / Verilator
// ============================================================================
// Stripped-down version of tb_mjpegzero_enc.sv:
//   - No internal signal probing (no generate-block hierarchical refs)
//   - No VCD dump by default (use +define+DUMP_VCD to enable)
//   - Exit-code friendly: prints "ALL TESTS PASSED" or "SOME TESTS FAILED"
//
// Usage (iverilog + vvp):
//   iverilog -g2012 -o sim.vvp \
//     rtl/bram_sdp.v rtl/dct_1d.v rtl/dct_2d.v \
//     rtl/input_buffer.v rtl/quantizer.v \
//     rtl/huffman_encoder.v rtl/bitstream_packer.v rtl/jfif_writer.v \
//     rtl/axi4_lite_regs.v rtl/mjpegzero_enc_top.v sim/tb_iverilog.sv
//   vvp sim.vvp
// ============================================================================

`timescale 1ns / 1ps

module tb_iverilog;

    // ========================================================================
    // Parameters
    // ========================================================================
    localparam CLK_PERIOD = 10;   // 100 MHz
`ifdef TB_IMG_WIDTH
    localparam IMG_WIDTH  = `TB_IMG_WIDTH;
`else
    localparam IMG_WIDTH  = 64;   // 4 MCUs wide
`endif
`ifdef TB_IMG_HEIGHT
    localparam IMG_HEIGHT = `TB_IMG_HEIGHT;
`else
    localparam IMG_HEIGHT = 8;    // 1 MCU row
`endif
    localparam NUM_PIXELS = IMG_WIDTH * IMG_HEIGHT;

`ifdef LITE_MODE
    localparam TB_LITE_MODE    = 1;
`else
    localparam TB_LITE_MODE    = 0;
`endif

`ifdef LITE_QUALITY
    localparam TB_LITE_QUALITY = `LITE_QUALITY;
`else
    localparam TB_LITE_QUALITY = 95;
`endif

`ifdef TEST_QUALITY
    localparam TB_TEST_QUALITY = `TEST_QUALITY;
`else
    localparam TB_TEST_QUALITY = 95;
`endif

`ifdef VERIFY_AXI_REGS
    localparam [31:0] TB_EXPECTED_QUALITY = TB_LITE_MODE ? TB_LITE_QUALITY : TB_TEST_QUALITY;
    localparam [31:0] TB_LITE_QUALITY_WRITE = (TB_LITE_QUALITY == 50) ? 75 : 50;
`endif

`ifdef EXIF_ENABLE
    localparam TB_EXIF_ENABLE   = 1;
`else
    localparam TB_EXIF_ENABLE   = 0;
`endif

`ifdef EXIF_X_RES
    localparam TB_EXIF_X_RES    = `EXIF_X_RES;
`else
    localparam TB_EXIF_X_RES    = 72;
`endif

`ifdef EXIF_Y_RES
    localparam TB_EXIF_Y_RES    = `EXIF_Y_RES;
`else
    localparam TB_EXIF_Y_RES    = 72;
`endif

`ifdef EXIF_RES_UNIT
    localparam TB_EXIF_RES_UNIT = `EXIF_RES_UNIT;
`else
    localparam TB_EXIF_RES_UNIT = 2;
`endif

`ifdef NUM_FRAMES
    localparam TB_NUM_FRAMES = `NUM_FRAMES;
`else
    localparam TB_NUM_FRAMES = 1;
`endif

`ifdef RGB_INPUT
    localparam TB_RGB_INPUT  = 1;
    localparam TB_VID_DATA_W = 24;
`else
    localparam TB_RGB_INPUT  = 0;
    localparam TB_VID_DATA_W = 16;
`endif

`ifdef RANDOM_GAPS
    localparam TB_RANDOM_GAPS = 1;
`else
    localparam TB_RANDOM_GAPS = 0;
`endif

// STREAM: frames are fed back to back (no wait for EOI), each frame reads its
// own slice of the vector file (NUM_FRAMES * NUM_PIXELS words) and is written
// to sim_output_f<k>.jpg. Used by python/verify_stream.py.
`ifdef STREAM
    localparam TB_STREAM = 1;
`else
    localparam TB_STREAM = 0;
`endif

// QUALITY_2: written to the QUALITY register halfway through frame 0's input.
// Frame 0 must keep its quality (latched per frame); later frames use QUALITY_2.
`ifdef QUALITY_2
    localparam TB_QUALITY_2 = `QUALITY_2;
`else
    localparam TB_QUALITY_2 = -1;
`endif

// TOGGLE_ENABLE: clear CTRL.enable for a while mid-frame 0, then set it again.
// Input must stall (not drop pixels) while disabled.
`ifdef TOGGLE_ENABLE
    localparam TB_TOGGLE_ENABLE = 1;
`else
    localparam TB_TOGGLE_ENABLE = 0;
`endif

`ifdef HUFF_BANKS
    localparam TB_HUFF_BANKS = `HUFF_BANKS;
`else
    localparam TB_HUFF_BANKS = 4;
`endif

// Restart interval (DRI): >0 emits a DRI segment + RST markers every N MCUs.
// Exercises the packer's restart pad/drain path (tail-bit padding before RSTn).
`ifdef RESTART_INTERVAL
    localparam TB_RESTART_INTERVAL = `RESTART_INTERVAL;
`else
    localparam TB_RESTART_INTERVAL = 0;
`endif

// Runtime frame size. TB_MAX_WIDTH/TB_MAX_HEIGHT set the DUT's MAX_WIDTH/
// MAX_HEIGHT (default: the IMG size). FRAME_DIMS (STREAM only): DIMS_HEX holds
// one {height, width} word per frame, written to FRAME_DIM (0x18) before that
// frame's first pixel, and TB_NUM_VEC is the total pixel count of all frames.
// FRAME_DIMS also checks CAPS and the FRAME_DIM write sanitizing.
// DIMS_EARLY (with FRAME_DIMS): write frame k+1's size right after frame k's
// start-of-frame pixel is accepted instead, so frame k must keep the size it
// latched at that pixel (with RGB_INPUT the pixel may still be inside the
// converter, or stalled there, when the write lands).
`ifdef TB_MAX_WIDTH
    localparam MAX_WIDTH = `TB_MAX_WIDTH;
`else
    localparam MAX_WIDTH = IMG_WIDTH;
`endif
`ifdef TB_MAX_HEIGHT
    localparam MAX_HEIGHT = `TB_MAX_HEIGHT;
`else
    localparam MAX_HEIGHT = IMG_HEIGHT;
`endif
`ifdef FRAME_DIMS
    localparam TB_FRAME_DIMS = 1;
`else
    localparam TB_FRAME_DIMS = 0;
`endif
`ifdef DIMS_EARLY
    localparam TB_DIMS_EARLY = 1;
`else
    localparam TB_DIMS_EARLY = 0;
`endif

    // ========================================================================
    // Signals
    // ========================================================================
    reg         clk;
    reg         rst_n;

    reg  [TB_VID_DATA_W-1:0] s_axis_vid_tdata;
    reg         s_axis_vid_tvalid;
    wire        s_axis_vid_tready;
    reg         s_axis_vid_tlast;
    reg         s_axis_vid_tuser;

    wire        m_axis_jpg_tvalid;
    wire [7:0]  m_axis_jpg_tdata;
    wire        m_axis_jpg_tlast;

    reg  [4:0]  s_axi_awaddr;
    reg         s_axi_awvalid;
    wire        s_axi_awready;
    reg  [31:0] s_axi_wdata;
    reg  [3:0]  s_axi_wstrb;
    reg         s_axi_wvalid;
    wire        s_axi_wready;
    wire [1:0]  s_axi_bresp;
    wire        s_axi_bvalid;
    reg         s_axi_bready;
    reg  [4:0]  s_axi_araddr;
    reg         s_axi_arvalid;
    wire        s_axi_arready;
    wire [31:0] s_axi_rdata;
    wire [1:0]  s_axi_rresp;
    wire        s_axi_rvalid;
    reg         s_axi_rready;

    // ========================================================================
    // Clock
    // ========================================================================
    initial clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;

    // ========================================================================
    // DUT
    // ========================================================================
    mjpegzero_enc_top #(
        .IMG_WIDTH     (IMG_WIDTH),
        .IMG_HEIGHT    (IMG_HEIGHT),
        .MAX_WIDTH     (MAX_WIDTH),
        .MAX_HEIGHT    (MAX_HEIGHT),
        .LITE_MODE     (TB_LITE_MODE),
        .LITE_QUALITY  (TB_LITE_QUALITY),
        .EXIF_ENABLE   (TB_EXIF_ENABLE),
        .EXIF_X_RES    (TB_EXIF_X_RES),
        .EXIF_Y_RES    (TB_EXIF_Y_RES),
        .EXIF_RES_UNIT (TB_EXIF_RES_UNIT),
        .RGB_INPUT     (TB_RGB_INPUT),
        .HUFF_BANKS    (TB_HUFF_BANKS)
    ) dut (
        .clk               (clk),
        .rst_n             (rst_n),
        .s_axis_vid_tdata  (s_axis_vid_tdata),
        .s_axis_vid_tvalid (s_axis_vid_tvalid),
        .s_axis_vid_tready (s_axis_vid_tready),
        .s_axis_vid_tlast  (s_axis_vid_tlast),
        .s_axis_vid_tuser  (s_axis_vid_tuser),
        .m_axis_jpg_tvalid (m_axis_jpg_tvalid),
        .m_axis_jpg_tdata  (m_axis_jpg_tdata),
        .m_axis_jpg_tlast  (m_axis_jpg_tlast),
        .s_axi_awaddr      (s_axi_awaddr),
        .s_axi_awvalid     (s_axi_awvalid),
        .s_axi_awready     (s_axi_awready),
        .s_axi_wdata       (s_axi_wdata),
        .s_axi_wstrb       (s_axi_wstrb),
        .s_axi_wvalid      (s_axi_wvalid),
        .s_axi_wready      (s_axi_wready),
        .s_axi_bresp       (s_axi_bresp),
        .s_axi_bvalid      (s_axi_bvalid),
        .s_axi_bready      (s_axi_bready),
        .s_axi_araddr      (s_axi_araddr),
        .s_axi_arvalid     (s_axi_arvalid),
        .s_axi_arready     (s_axi_arready),
        .s_axi_rdata       (s_axi_rdata),
        .s_axi_rresp       (s_axi_rresp),
        .s_axi_rvalid      (s_axi_rvalid),
        .s_axi_rready      (s_axi_rready)
    );

    // ========================================================================
    // Test vector storage
    // ========================================================================
`ifdef TB_NUM_VEC
    localparam NUM_VEC = `TB_NUM_VEC;
`else
    localparam NUM_VEC = TB_STREAM ? NUM_PIXELS * TB_NUM_FRAMES : NUM_PIXELS;
`endif
    // Pixels fed in the whole run (watchdog scaling)
    localparam TOTAL_PIXELS = TB_STREAM ? NUM_VEC : NUM_PIXELS * TB_NUM_FRAMES;
    reg [TB_VID_DATA_W-1:0] vid_data [0:NUM_VEC-1];
    reg [31:0] frame_dims [0:TB_NUM_FRAMES-1];   // FRAME_DIMS: {height, width}

    initial begin
`ifdef FRAME_DIMS
        $readmemh(`DIMS_HEX, frame_dims);
`endif
`ifdef TV_HEX_FILE
        $readmemh(`TV_HEX_FILE, vid_data);
`else
        if (TB_RGB_INPUT)
            $readmemh("test_vectors/rgb_input.hex", vid_data);
        else
            $readmemh("test_vectors/yuyv_input.hex", vid_data);
`endif
    end

    // ========================================================================
    // Output capture
    // ========================================================================
    integer output_file;
    integer output_byte_cnt;
    integer frames_completed;
    reg     saw_soi;
    reg     saw_eoi;
    reg [7:0] prev_byte;

    initial begin
        if (TB_STREAM)
            output_file  = $fopen("sim_output_f0.jpg", "wb");
        else
            output_file  = $fopen("sim_output.jpg", "wb");
        output_byte_cnt  = 0;
        frames_completed = 0;
        saw_soi          = 0;
        saw_eoi          = 0;
        prev_byte        = 0;
    end

    always @(posedge clk) begin
        if (m_axis_jpg_tvalid) begin
            $fwrite(output_file, "%c", m_axis_jpg_tdata);

            if (output_byte_cnt == 1 && prev_byte == 8'hFF && m_axis_jpg_tdata == 8'hD8)
                saw_soi = 1;
            if (output_byte_cnt > 2 && prev_byte == 8'hFF && m_axis_jpg_tdata == 8'hD9)
                saw_eoi = 1;

            prev_byte       = m_axis_jpg_tdata;
            output_byte_cnt = output_byte_cnt + 1;
        end

        if (m_axis_jpg_tlast && m_axis_jpg_tvalid) begin
            $fclose(output_file);
            $display("[%0t] Frame %0d complete: %0d bytes", $time, frames_completed, output_byte_cnt);
            frames_completed = frames_completed + 1;
            // Re-open for next frame (resets to the same filename; last frame is what remains)
            if (frames_completed < TB_NUM_FRAMES) begin
                if (TB_STREAM)
                    output_file = $fopen($sformatf("sim_output_f%0d.jpg", frames_completed), "wb");
                else
                    output_file = $fopen("sim_output.jpg", "wb");
                output_byte_cnt = 0;
                saw_soi         = 0;
                saw_eoi         = 0;
                prev_byte       = 0;
            end
        end
    end

`ifdef PERF
    // ========================================================================
    // Throughput probe (python/measure_throughput.py). Measures the encode
    // window from the first block the input buffer issues to the Huffman
    // encoder's last end-of-block, and the Huffman controller state per cycle.
    // ========================================================================
    integer perf_cyc, perf_blocks, perf_ring_full, perf_pk_stall, perf_dct_idle;
    integer perf_state [0:15];
    integer perf_i;
    reg     perf_on;
    initial begin
        perf_on = 0; perf_cyc = 0; perf_blocks = 0;
        perf_ring_full = 0; perf_pk_stall = 0; perf_dct_idle = 0;
        for (perf_i = 0; perf_i < 16; perf_i = perf_i + 1) perf_state[perf_i] = 0;
    end
    always @(posedge clk) begin
        if (!perf_on && dut.ibuf_blk_valid && dut.ibuf_blk_sob && dut.ibuf_blk_ready)
            perf_on = 1;
        if (perf_on && perf_blocks < IMG_WIDTH / 4) begin
            perf_cyc = perf_cyc + 1;
            perf_state[dut.u_huffman.ctl] = perf_state[dut.u_huffman.ctl] + 1;
            if (dut.pipeline_depth >= dut.HUFF_BANKS_CAP) perf_ring_full = perf_ring_full + 1;
            if (dut.u_huffman.out_valid && !dut.u_bitpacker.bp_ready)
                perf_pk_stall = perf_pk_stall + 1;
            if (!(dut.ibuf_blk_valid && dut.ibuf_blk_ready)) perf_dct_idle = perf_dct_idle + 1;
            if (dut.huff_out_eob && dut.huff_out_valid && dut.huff_bp_ready) begin
                perf_blocks = perf_blocks + 1;
                if (perf_blocks == IMG_WIDTH / 4) begin
                    $display("PERF blocks=%0d cycles=%0d ring_full=%0d packer_stall=%0d ibuf_idle=%0d",
                             perf_blocks, perf_cyc, perf_ring_full, perf_pk_stall, perf_dct_idle);
                    $write("PERF states");
                    for (perf_i = 0; perf_i < 4; perf_i = perf_i + 1)
                        $write(" %0d", perf_state[perf_i]);
                    $write("\n");
                end
            end
        end
    end
`endif

    // ========================================================================
    // AXI-Lite write task
    // ========================================================================
    // Drive on negedge, sample handshakes on posedge (race-free against the
    // DUT's combinational AWREADY/WREADY).
    task axi_write(input [4:0] addr, input [31:0] data);
        reg aw_done, w_done, b_done;
        begin
            @(negedge clk);
            s_axi_awaddr  = addr;
            s_axi_awvalid = 1;
            s_axi_wdata   = data;
            s_axi_wstrb   = 4'hF;
            s_axi_wvalid  = 1;
            s_axi_bready  = 1;
            aw_done = 0;
            w_done  = 0;
            b_done  = 0;

            while (!(aw_done && w_done)) begin
                @(posedge clk);
                if (s_axi_awvalid && s_axi_awready) aw_done = 1;
                if (s_axi_wvalid  && s_axi_wready)  w_done  = 1;
                @(negedge clk);
                if (aw_done) s_axi_awvalid = 0;
                if (w_done)  s_axi_wvalid  = 0;
            end

            while (!b_done) begin
                @(posedge clk);
                if (s_axi_bvalid && s_axi_bready) b_done = 1;
            end
            @(negedge clk);
            s_axi_bready = 0;
        end
    endtask

    // ========================================================================
    // AXI-Lite read task
    // ========================================================================
    // Drive on negedge, sample handshakes on posedge: AR handshake, then
    // capture RDATA on the R handshake.
    task axi_read(input [4:0] addr, output reg [31:0] data);
        reg ar_done, r_done;
        begin
            @(negedge clk);
            s_axi_araddr  = addr;
            s_axi_arvalid = 1;
            s_axi_rready  = 1;
            ar_done = 0;
            r_done  = 0;

            while (!ar_done) begin
                @(posedge clk);
                if (s_axi_arvalid && s_axi_arready) ar_done = 1;
                @(negedge clk);
                if (ar_done) s_axi_arvalid = 0;
            end
            while (!r_done) begin
                @(posedge clk);
                if (s_axi_rvalid && s_axi_rready) begin
                    r_done = 1;
                    data   = s_axi_rdata;
                end
            end
            @(negedge clk);
            s_axi_rready = 0;
        end
    endtask

    // ========================================================================
    // Pseudo-random gap generator (16-bit LFSR, taps at 16,15,13,4)
    // ========================================================================
    reg [15:0] lfsr;
    initial lfsr = 16'hACE1;
    task lfsr_step;
        begin
            lfsr = {lfsr[14:0], lfsr[15] ^ lfsr[14] ^ lfsr[12] ^ lfsr[3]};
        end
    endtask

    // ========================================================================
    // Stimulus and validation
    // ========================================================================
    integer x, y, pixel_idx, frame_num;
    integer fw, fh;          // this frame's width/height
    reg     mid_f0;          // pulses halfway through frame 0's input
    reg     axi_busy;        // serializes the side-channel AXI writes
    integer pass_cnt, fail_cnt;
    integer gap_cycles;
    reg [31:0] reg_val;

    task check_reg(input [4:0] addr, input [31:0] expected, input [8*24-1:0] what);
        begin
            axi_read(addr, reg_val);
            if (reg_val == expected) begin
                $display("PASS: %0s = 0x%08h", what, reg_val);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("FAIL: %0s = 0x%08h, expected 0x%08h", what, reg_val, expected);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    initial begin
        $display("====================================");
        $display("mjpegZero CI Testbench");
        $display("Image: %0d x %0d  LITE_MODE=%0d  RGB_INPUT=%0d  RANDOM_GAPS=%0d",
                 IMG_WIDTH, IMG_HEIGHT, TB_LITE_MODE, TB_RGB_INPUT, TB_RANDOM_GAPS);
        $display("====================================");

        rst_n             = 0;
        s_axis_vid_tdata  = 0;
        s_axis_vid_tvalid = 0;
        s_axis_vid_tlast  = 0;
        s_axis_vid_tuser  = 0;
        s_axi_awaddr      = 0;
        s_axi_awvalid     = 0;
        s_axi_wdata       = 0;
        s_axi_wstrb       = 0;
        s_axi_wvalid      = 0;
        s_axi_bready      = 0;
        s_axi_araddr      = 0;
        s_axi_arvalid     = 0;
        s_axi_rready      = 0;
        pass_cnt          = 0;
        fail_cnt          = 0;
        mid_f0            = 0;
        axi_busy          = 0;

        repeat(10) @(posedge clk);
        rst_n = 1;
        repeat(5)  @(posedge clk);

        axi_write(5'h00, 32'h1);             // CTRL: enable=1
        axi_write(5'h0C, TB_TEST_QUALITY);  // Quality (full mode only; ignored in LITE_MODE)
        axi_write(5'h10, TB_RESTART_INTERVAL); // Restart interval (DRI); 0 = off

        if (TB_FRAME_DIMS) begin
            // CAPS, FRAME_DIM reset value, and write sanitizing (whole MCUs,
            // 1 MCU minimum, capacity maximum)
            check_reg(5'h1C, {MAX_HEIGHT[15:0], MAX_WIDTH[15:0]}, "CAPS");
            check_reg(5'h18, {IMG_HEIGHT[15:0], IMG_WIDTH[15:0]}, "FRAME_DIM reset");
            axi_write(5'h18, 32'h0000_0000);
            check_reg(5'h18, {16'd8, 16'd16}, "FRAME_DIM <- 0x0");
            axi_write(5'h18, 32'hFFFF_FFFF);
            check_reg(5'h18, {MAX_HEIGHT[15:0], MAX_WIDTH[15:0]}, "FRAME_DIM <- all ones");
            axi_write(5'h18, {16'd21, 16'd37});
            check_reg(5'h18, {(MAX_HEIGHT < 16 ? MAX_HEIGHT[15:0] : 16'd16),
                              (MAX_WIDTH  < 32 ? MAX_WIDTH[15:0]  : 16'd32)},
                      "FRAME_DIM <- 21/37");
        end

        repeat(600) @(posedge clk); // Wait for Q-table update

        // Feed TB_NUM_FRAMES frames; wait for each JPEG output before next
        // (STREAM: back to back, no wait)
        for (frame_num = 0; frame_num < TB_NUM_FRAMES; frame_num = frame_num + 1) begin
            fw = IMG_WIDTH;
            fh = IMG_HEIGHT;
            if (TB_FRAME_DIMS) begin
                // Takes effect at this frame's start-of-frame word, while the
                // previous frame is still being encoded
                fw = frame_dims[frame_num][15:0];
                fh = frame_dims[frame_num][31:16];
                if (!TB_DIMS_EARLY || frame_num == 0) begin
                    wait(!axi_busy);
                    axi_write(5'h18, frame_dims[frame_num]);
                end
            end
            $display("[%0t] Feeding frame %0d/%0d (%0dx%0d, %0d pixels)...",
                     $time, frame_num, TB_NUM_FRAMES - 1, fw, fh, fw * fh);
            // STREAM: each frame reads the next slice of the vector file
            if (!TB_STREAM || frame_num == 0)
                pixel_idx = 0;
            for (y = 0; y < fh; y = y + 1) begin
                for (x = 0; x < fw; x = x + 1) begin
                    // Random backpressure gap: ~10% of pixels get 1-3 idle cycles
                    if (TB_RANDOM_GAPS) begin
                        lfsr_step;
                        if (lfsr[3:0] < 4'd2) begin  // ~12.5% probability
                            gap_cycles = (lfsr[5:4] == 2'b00) ? 3 :
                                         (lfsr[5:4] == 2'b01) ? 2 : 1;
                            @(negedge clk);
                            s_axis_vid_tvalid = 0;
                            repeat(gap_cycles) @(negedge clk);
                        end
                    end
                    if (TB_FRAME_DIMS && TB_DIMS_EARLY && y == 0 && x == 1 &&
                        frame_num < TB_NUM_FRAMES - 1) begin
                        // next frame's size, right after this frame's SOF
                        // pixel (accepted at the last posedge: drop valid first)
                        @(negedge clk);
                        s_axis_vid_tvalid = 0;
                        wait(!axi_busy);
                        axi_write(5'h18, frame_dims[frame_num + 1]);
                    end
                    @(negedge clk);
                    s_axis_vid_tvalid = 1;
                    s_axis_vid_tuser  = (x == 0 && y == 0) ? 1 : 0;
                    s_axis_vid_tlast  = (x == fw - 1) ? 1 : 0;
                    s_axis_vid_tdata  = vid_data[pixel_idx];
                    pixel_idx = pixel_idx + 1;
                    if (frame_num == 0 && y == fh / 2 && x == 0)
                        mid_f0 = 1;
                    while (!s_axis_vid_tready) @(negedge clk);
                end
            end

            // Hold valid/last until posedge; #1 keeps de-assert after active region
            @(posedge clk); #1;
            s_axis_vid_tvalid = 0;
            s_axis_vid_tlast  = 0;
            s_axis_vid_tuser  = 0;

            // Wait for this frame's JPEG output before sending next frame
            if (frame_num < TB_NUM_FRAMES - 1 && !TB_STREAM) begin
                wait(frames_completed == frame_num + 1);
                repeat(20) @(posedge clk);
            end
        end

        // Wait for every frame's EOI, then let the pipeline settle
        wait(frames_completed == TB_NUM_FRAMES);
        repeat(2000) @(posedge clk);
        wait(!axi_busy);

        // ====================================================================
        // Validation
        // ====================================================================
        $display("");
        $display("====================================");
        $display("VALIDATION");
        $display("====================================");
        $display("Output bytes: %0d", output_byte_cnt);

        if (saw_soi) begin
            $display("PASS: SOI marker (FFD8) found");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: SOI marker not found");
            fail_cnt = fail_cnt + 1;
        end

        if (saw_eoi) begin
            $display("PASS: EOI marker (FFD9) found");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: EOI marker not found");
            fail_cnt = fail_cnt + 1;
        end

        if (output_byte_cnt > 100 && output_byte_cnt < MAX_WIDTH * MAX_HEIGHT * 3 + 4096) begin
            $display("PASS: Output size %0d bytes is reasonable", output_byte_cnt);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: Output size %0d bytes unexpected", output_byte_cnt);
            fail_cnt = fail_cnt + 1;
        end

        if (output_byte_cnt > 0) begin
            $display("PASS: Encoder produced output");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: No output produced");
            fail_cnt = fail_cnt + 1;
        end

`ifdef VERIFY_AXI_REGS
        // ====================================================================
        // AXI Register Checks
        // ====================================================================
        $display("");
        $display("====================================");
        $display("AXI REGISTER CHECKS");
        $display("====================================");

        // A write of a different value must leave Lite quality unchanged.
        if (TB_LITE_MODE == 1)
            axi_write(5'h0C, TB_LITE_QUALITY_WRITE);
        axi_read(5'h0C, reg_val);
        if (reg_val == TB_EXPECTED_QUALITY) begin
            $display("PASS: QUALITY reg = %0d", reg_val);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: QUALITY reg = %0d (expected %0d)", reg_val, TB_EXPECTED_QUALITY);
            fail_cnt = fail_cnt + 1;
        end

        // FRAME_CNT register
        axi_read(5'h08, reg_val);
        if (reg_val == TB_NUM_FRAMES) begin
            $display("PASS: FRAME_CNT = %0d", reg_val);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: FRAME_CNT = %0d, expected %0d", reg_val, TB_NUM_FRAMES);
            fail_cnt = fail_cnt + 1;
        end

        // FRAME_SIZE register — total JPEG bytes (SOI..EOI) of the last frame
        axi_read(5'h14, reg_val);
        if (reg_val == output_byte_cnt) begin
            $display("PASS: FRAME_SIZE = %0d (last frame's JPEG size)", reg_val);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: FRAME_SIZE = %0d (expected %0d)", reg_val, output_byte_cnt);
            fail_cnt = fail_cnt + 1;
        end

        // STATUS frame_done bit (W1C, should be set after encoding)
        axi_read(5'h04, reg_val);
        if (reg_val[1]) begin
            $display("PASS: STATUS[1] frame_done is set");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: STATUS[1] frame_done not set");
            fail_cnt = fail_cnt + 1;
        end

        // Clear frame_done via W1C write, then verify cleared
        axi_write(5'h04, 32'h2);
        axi_read(5'h04, reg_val);
        if (!reg_val[1]) begin
            $display("PASS: STATUS[1] frame_done W1C clear works");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: STATUS[1] frame_done not cleared after W1C");
            fail_cnt = fail_cnt + 1;
        end

        // RESTART register write/readback
        axi_write(5'h10, 32'h7);
        axi_read(5'h10, reg_val);
        if (reg_val[15:0] == 16'h7) begin
            $display("PASS: RESTART reg write/readback = 7");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("FAIL: RESTART reg = %0h, expected 7", reg_val[15:0]);
            fail_cnt = fail_cnt + 1;
        end
        axi_write(5'h10, 32'h0);  // restore
`endif

        $display("------------------------------------");
        $display("Tests passed: %0d", pass_cnt);
        $display("Tests failed: %0d", fail_cnt);
        $display("====================================");

        if (fail_cnt == 0)
            $display("ALL TESTS PASSED");
        else
            $display("SOME TESTS FAILED");

        $display("Output saved to sim_output.jpg");
        $display("====================================");

        $finish;
    end

    // ========================================================================
    // Mid-frame register activity (QUALITY_2 / TOGGLE_ENABLE)
    // ========================================================================
    initial begin
        if (TB_QUALITY_2 >= 0 || TB_TOGGLE_ENABLE) begin
            wait(mid_f0);
            axi_busy = 1;
            if (TB_QUALITY_2 >= 0) begin
                $display("[%0t] Mid-frame 0: QUALITY <= %0d", $time, TB_QUALITY_2);
                axi_write(5'h0C, TB_QUALITY_2);
            end
            if (TB_TOGGLE_ENABLE) begin
                $display("[%0t] Mid-frame 0: ENABLE <= 0 for 3000 cycles", $time);
                axi_write(5'h00, 32'h0);
                repeat(3000) @(posedge clk);
                axi_write(5'h00, 32'h1);
            end
            axi_busy = 0;
        end
    end

    // ========================================================================
    // Watchdog
    // ========================================================================
    initial begin
        #(50_000_000 + 200 * TOTAL_PIXELS);
        $display("WATCHDOG TIMEOUT");
        $display("Output bytes so far: %0d", output_byte_cnt);
        $finish;
    end

    // ========================================================================
    // AXI4-Lite protocol assertions
    // ========================================================================
    // Lightweight checks for the DUT's AXI4-Lite slave.
    // The DUT uses registered ready/valid outputs (1-cycle accept latency),
    // so assertions track the valid→ready→response sequence rather than
    // checking combinational same-cycle relationships.

    // R channel: rvalid must follow an arvalid assertion within a few cycles
    reg [2:0] ar_seen_cnt;  // counts cycles since arvalid was seen
    initial ar_seen_cnt = 0;
    always @(posedge clk) begin
        if (!rst_n) begin
            ar_seen_cnt <= 0;
        end else begin
            if (s_axi_arvalid && s_axi_arready)
                ar_seen_cnt <= 3'd4;  // expect rvalid within 4 cycles
            else if (ar_seen_cnt > 0 && s_axi_rvalid)
                ar_seen_cnt <= 0;     // got response, clear
            else if (ar_seen_cnt > 0)
                ar_seen_cnt <= ar_seen_cnt - 1;
        end
    end
    // If ar_seen_cnt expires without rvalid, the slave didn't respond
    always @(posedge clk) begin
        if (rst_n && ar_seen_cnt == 1 && !s_axi_rvalid) begin
            $display("ASSERT FAIL: s_axi_rvalid not seen within 4 cycles of AR handshake @ %0t", $time);
        end
    end

    // B channel: bvalid must follow an AW+W handshake within a few cycles
    reg [2:0] aw_seen_cnt;
    initial aw_seen_cnt = 0;
    always @(posedge clk) begin
        if (!rst_n) begin
            aw_seen_cnt <= 0;
        end else begin
            if (s_axi_awvalid && s_axi_awready)
                aw_seen_cnt <= 3'd4;  // expect bvalid within 4 cycles
            else if (aw_seen_cnt > 0 && s_axi_bvalid)
                aw_seen_cnt <= 0;
            else if (aw_seen_cnt > 0)
                aw_seen_cnt <= aw_seen_cnt - 1;
        end
    end
    always @(posedge clk) begin
        if (rst_n && aw_seen_cnt == 1 && !s_axi_bvalid) begin
            $display("ASSERT FAIL: s_axi_bvalid not seen within 4 cycles of AW handshake @ %0t", $time);
        end
    end

    // JPEG output: tvalid must not be high when tdata is X/unknown
    // (catches uninitialized pipeline paths)
    always @(posedge clk) begin
        if (rst_n && m_axis_jpg_tvalid && (^m_axis_jpg_tdata === 1'bx)) begin
            $display("ASSERT FAIL: m_axis_jpg_tdata is X while tvalid=1 @ %0t", $time);
        end
    end

`ifdef DUMP_VCD
`ifndef VCD_FILE
  `define VCD_FILE "tb_iverilog.vcd"
`endif
    initial begin
        $dumpfile(`VCD_FILE);
        $dumpvars(0, tb_iverilog);
    end
`endif

endmodule
