`timescale 1ns/1ps
// ============================================================================
// C1530 Datassette subsystem
//
// Keeps the top-level clean by grouping all TAP/Datasette related logic:
// - TAP load tracking and version capture
// - accurate TAP time-map scanner for FF/REW
// - counter -> TAP offset time map RAM
// - FF/REW/STOP/PLAY transport state
// - C1530 player instance
// - tape counter video overlay
//
// c64.sv supplies the memory port. Chameleon96 accepts bytes on a DDR
// handshake. The original SDRAM target uses fixed I/O cycle timing.
// ============================================================================

module tape_subsystem (
	input         clk,
	input         ce,
	input         reset_n,
	input         hblank,
	input         vblank,
	input         ntsc,

	// TAP download/ioctl stream
	input         ioctl_download,
	input         ioctl_wr,
	input   [7:0] ioctl_data,
	input         load_tap,
	output        ioctl_wait,

`ifdef MISTER_CHAMELEON96
	input  [26:0] ioctl_addr,
	output        tap_store,
	input         tap_store_wait,
	output        tap_fetch,
	input         tap_fetch_valid,
	input   [7:0] tap_fetch_data,
`else
	input  [24:0] ioctl_addr,
	input         io_cycle,
	input   [7:0] sdram_data,
`endif

	// OSD/key transport controls. Inputs are pulses except counter_enable.
	input         cmd_play,
	input         cmd_stop,
	input         cmd_rew,
	input         cmd_ff,
	input         cmd_unload,
	input         cmd_counter_reset,
	input         counter_enable,
	input         tape_autoplay_off,
	input         tape_autounload_off,

	// C1530/C64 cassette lines
	input         cass_write,
	input         cass_motor,
	output reg    cass_sense,
	output        cass_read,
	output        cass_run,
	output        cass_finish,

	// Status back to top-level
	output        tap_loaded,
	output [24:0] tap_play_addr,
	output [24:0] tap_last_addr,

	// Overlay color: 0=transparent, 1=green, 2=yellow, 3=red, 4=blue
	output [2:0]  pixel_color
);

wire       tap_download = ioctl_download & load_tap;
wire       tap_reset;
reg        tape_end;
wire       tap_at_end;

reg        tap_ready_gated;
wire       tap_ready;

reg [24:0] tap_play_addr_r;
reg         old_tap_download;
wire        tap_download_start = ~old_tap_download & tap_download;
wire        tap_done = old_tap_download & ~tap_download;
wire        tap_scanner_wait;

`ifdef MISTER_CHAMELEON96
// Keep the full HPS offset until the 16 MiB limit has been checked.
// Reject a discontinuous or oversized image instead of wrapping a write
// or letting the scanner build a map for bytes that were never stored.
reg  [24:0] tap_size = 0;
reg         rejected = 0;
wire [24:0] next_offset = tap_download_start ? 25'd0 : tap_size;
wire        in_range = !next_offset[24] && ioctl_addr == {2'd0, next_offset};
wire        tap_byte = tap_download && ioctl_wr && reset_n && !cmd_unload &&
                       (tap_download_start || !rejected) && in_range && !tap_store_wait;
assign tap_store = tap_byte;
assign ioctl_wait = tap_download && (tap_scanner_wait || tap_byte || tap_store_wait);

always @(posedge clk) begin
	if (!reset_n || cmd_unload || tape_end) begin
		tap_size <= 0;
		rejected <= 0;
	end else if (tap_download) begin
		if (tap_download_start) begin
			tap_size <= 0;
			rejected <= 0;
		end
		if (tap_byte) tap_size <= next_offset + 1'd1;
		else if (ioctl_wr) rejected <= 1;
	end
end

// The non-showahead FIFO needs one byte of look-ahead after the payload.
wire [24:0] tap_last_addr_r = (!rejected && tap_size > 25'd20) ? tap_size + 1'd1 : 25'd0;
wire scanner_reset_n = reset_n && !tape_end && !cmd_unload && (tap_download || (|tap_last_addr_r));
`else
reg [24:0] tap_last_addr_r;
wire tap_byte = ioctl_wr & load_tap;
wire scanner_reset_n = reset_n & ~tape_end & ~cmd_unload;
assign ioctl_wait = tap_download & tap_scanner_wait;
`endif
assign tap_play_addr = tap_play_addr_r;
assign tap_last_addr = tap_last_addr_r;

assign tap_reset  = ~reset_n | tap_download | cmd_unload | !(|tap_last_addr_r) | tape_end;
assign tap_loaded = (|tap_last_addr_r) && tap_ready_gated; // keep mounted at end-of-tape
assign tap_at_end = tap_loaded && (tap_play_addr_r >= tap_last_addr_r);

always @(posedge clk) begin
	if (tap_reset) tap_ready_gated <= 1'b0;
	else           tap_ready_gated <= tap_ready;
end

// Capture the version from the same byte stream as the scanner.
reg [1:0] tap_version;
always @(posedge clk) begin
	if (tap_byte && ioctl_addr == 12) begin
		tap_version <= ioctl_data[1:0];
	end
end

// --- TAP time map for accurate FF/REW ---
wire [12:0] tap_map_max;
wire [24:0] tap_map_wrdata;
wire [12:0] tap_map_wraddr;
wire        tap_map_wr;
wire [24:0] tap_map_rddata;
reg  [12:0] tap_map_rdaddr;
reg         tap_map_update;
reg         tap_map_update_d;

always @(posedge clk) begin
	if (!reset_n) old_tap_download <= 1'b0;
	else          old_tap_download <= tap_download;
end

tap_scanner #(.THRESH_BASE(2693), .THRESH_INC(6), .ABS_MAX(8191), .MAP_AW(13)) tap_scanner
(
	.clk(clk),
	.reset_n(scanner_reset_n),
	.start(tap_download_start),
	.tap_wr(tap_byte),
	.tap_addr(ioctl_addr[24:0]),
	.tap_data(ioctl_data),
	.tap_done(tap_done),
	.map_wr(tap_map_wr),
	.map_addr(tap_map_wraddr),
	.map_data(tap_map_wrdata),
	.busy(),
	.ready(tap_ready),
	.map_max(tap_map_max),
	.wait_req(tap_scanner_wait)
);

tap_time_map #(.AW(13), .DW(25)) tap_time_map
(
	.clk(clk),
	.wr_addr(tap_map_wraddr),
	.wr_data(tap_map_wrdata),
	.wr_en(tap_map_wr),
	.rd_addr(tap_map_rdaddr),
	.rd_data(tap_map_rddata)
);

// --- Transport state shared by counter and C1530 feed control ---
reg        tape_ff  = 1'b0;
reg        tape_rew = 1'b0;
wire       tape_winding = tape_ff | tape_rew;

// --- Tape counter overlay ---
wire [12:0] tc_abs_count;
wire        tc_wind_step;

tape_counter #(.ABS_MAX(8191)) tape_counter
(
	.clk(clk),
	.ce(ce),
	.hblank(hblank),
	.vblank(vblank),
	.ntsc(ntsc),

	.enable(counter_enable),
	.tape_loaded(tap_loaded),
	.new_tape(tap_reset),
	.counter_reset(cmd_counter_reset),
	.tap_play_addr(tap_play_addr_r),
	.tap_last_addr(tap_last_addr_r),

	.cass_run(cass_run),
	.cass_sense(cass_sense),

	.ff(tape_ff),
	.rew(tape_rew),

	.wind_step(tc_wind_step),
	.abs_count(tc_abs_count),

	.pixel_color(pixel_color)
);

// --- Transport and C1530 feed control ---
// Pulses used to keep the C1530 FIFO aligned with seek operations.
reg        tape_seek_reset = 1'b0;

wire       tap_wrfull;
`ifdef MISTER_CHAMELEON96
// Advance only when the FIFO samples the requested byte. Generate the
// final look-ahead locally, including for a full 16 MiB image.
wire padding = tap_play_addr_r == tap_size;
wire feed = tap_loaded && !tap_reset && !tape_winding && !tap_map_update &&
            !tap_map_update_d && !tape_seek_reset && !tap_wrfull && !tap_at_end;
assign tap_fetch = feed && !padding;
wire       fifo_write = feed && (padding || tap_fetch_valid);
wire [7:0] fifo_data = padding ? 8'd0 : tap_fetch_data;
wire       advance = fifo_write;
localparam [24:0] SEEK_BACK = 25'd20;

// Counting reel steps can indicate the end before a short tape even
// starts. Wait until the last byte reached the FIFO and playback finished
// or the motor actually stopped.
reg prev_motor_off;
always @(posedge clk) prev_motor_off <= cass_run;
wire auto_end = tap_at_end && !tape_winding &&
                (cass_finish || (cass_run && !prev_motor_off));
`else
// Original SDRAM feeder. Its write strobe is pipelined by two clocks,
// with one more byte queued than on the DDR path when seeking.
reg  [1:0] tap_wrreq;
reg        io_cycleD, read_cyc;
wire       fifo_write = tap_wrreq[1];
wire [7:0] fifo_data = sdram_data;
wire       advance = io_cycle && io_cycleD && read_cyc && !tape_winding;
localparam [24:0] SEEK_BACK = 25'd21;
wire auto_end = (cass_run && (tc_abs_count >= tap_map_max - 5'd5)) ||
                ((tc_abs_count + 1'b1 >= tap_map_max) && !cass_sense);

always @(posedge clk) begin
	io_cycleD <= io_cycle;
	tap_wrreq <= {tap_wrreq[0], advance && !tap_reset};
	if (tap_reset) tap_last_addr_r <= tap_download ? ioctl_addr + 2'd2 : 25'd0;
	if (tap_reset || tape_winding || advance) read_cyc <= 1'b0;
	else if (!io_cycle && io_cycleD && !tap_wrfull && tap_loaded && !tap_at_end) read_cyc <= 1'b1;
end
`endif

always @(posedge clk) begin
	reg cmd_ff_d, cmd_rew_d, cmd_play_d, cmd_stop_d;
	
	cmd_ff_d <= cmd_ff;
	cmd_rew_d <= cmd_rew;
	cmd_play_d <= cmd_play;
	cmd_stop_d <= cmd_stop;

	tap_map_update_d <= tap_map_update;
	tap_map_update <= 1'b0;
	tape_seek_reset <= 1'b0;

	if (tap_reset) begin
		tap_play_addr_r <= 25'd0;
		cass_sense      <= tape_autoplay_off | ~tap_download;
		tape_ff         <= 1'b0;
		tape_rew        <= 1'b0;
		tap_map_rdaddr  <= 13'd0;
		tap_map_update  <= 1'b0;
		tap_map_update_d<= 1'b0;
		tape_seek_reset <= 1'b0;
		tape_end        <= 1'b0;
	end else begin

		if (tap_loaded) begin

			// FF/REW
			if ((~cmd_ff_d && cmd_ff) || (~cmd_rew_d && cmd_rew))  begin
				tape_ff  <= 0;
				tape_rew <= 0;
				if(!tape_ff && !tape_rew) begin
					tape_ff  <= cmd_ff;
					tape_rew <= ~cmd_ff;
				end
			end

			// PLAY/STOP
			if ((~cmd_play_d && cmd_play) || (~cmd_stop_d && cmd_stop)) begin
				tape_ff  <= 0;
				tape_rew <= 0;
				cass_sense <= ~cass_sense | cmd_stop;
			end
		end

		// Auto-stop at tape bounds.
		if (tape_ff  && (tc_abs_count + 1'b1 >= tap_map_max)) tape_ff  <= 1'b0;
		if (tape_rew && !tc_abs_count) tape_rew <= 1'b0;
		
		if (!tape_autounload_off && auto_end) tape_end <= 1;

		if (tape_winding) begin
			if (tc_wind_step) begin
				if (tape_ff && (tc_abs_count + 1'b1 < tap_map_max)) begin
					tap_map_rdaddr <= tc_abs_count + 1'b1;
					tap_map_update <= 1'b1;
				end else if (tape_rew && tc_abs_count) begin
					tap_map_rdaddr <= tc_abs_count - 1'b1;
					tap_map_update <= 1'b1;
				end
			end
		end else if (advance) tap_play_addr_r <= tap_play_addr_r + 1'b1;

		// Restart the FIFO before the token selected by the seek map.
		if (tap_map_update_d) begin
			tap_play_addr_r <= (tap_map_rddata > SEEK_BACK) ? (tap_map_rddata - SEEK_BACK) : 25'd0;
			tape_seek_reset <= 1'b1;
		end
	end
end

c1530 c1530
(
	.clk32(clk),
	.restart_tape(tap_reset | tape_seek_reset),
	.wav_mode(1'b0),
	.tap_version(tap_version),
	.host_tap_in(fifo_data),
	.host_tap_wrreq(fifo_write),
	.tap_fifo_wrfull(tap_wrfull),
	.tap_fifo_error(cass_finish),
	.cass_read(cass_read),
	.cass_write(cass_write),
	.cass_motor(cass_motor),
	.cass_sense(cass_sense),
	.cass_run(cass_run)
);

endmodule