// Chameleon96 C64 cassette storage on the same 64-bit Avalon port as the
// two 1541 drives. All clients run on clk_sys. The drive arbiter already
// serializes reads and issues only single-word writes.
module ch96_tap_ddr (
	input         clk,

	// HPS uploads one byte at a time and observes store_wait.
	input         store,
	input  [23:0] store_addr,
	input   [7:0] store_data,
	output        store_wait,

	// A byte is consumed only on fetch && fetch_valid. The address may
	// change during a miss (rewind, unload, or a new tape).
	input         fetch,
	input  [23:0] fetch_addr,
	output  [7:0] fetch_data,
	output        fetch_valid,

	input   [7:0] drv_ddram_burstcnt,
	input  [28:0] drv_ddram_addr,
	input         drv_ddram_rd,
	input         drv_ddram_we,
	input  [63:0] drv_ddram_din,
	input   [7:0] drv_ddram_be,
	output        drv_ddram_busy,
	output        drv_ddram_ready,

	input         DDRAM_BUSY,
	input  [63:0] DDRAM_DOUT,
	input         DDRAM_DOUT_READY,
	output  [7:0] DDRAM_BURSTCNT,
	output [28:0] DDRAM_ADDR,
	output        DDRAM_RD,
	output        DDRAM_WE,
	output [63:0] DDRAM_DIN,
	output  [7:0] DDRAM_BE
);

// Byte addresses 0x1BC00000..0x1CBFFFFF. The 24-bit offset is checked
// before truncation by tape_subsystem. Avalon addresses count 64-bit words.
localparam [31:0] TAP_BASE = 32'h1BC00000;
localparam [1:0] DRIVES = 0, WRITE_BYTE = 1, READ_WORD = 2, WAIT_DATA = 3;
reg [1:0] state = DRIVES;
reg [7:0] drive_beats = 0;
reg       pending = 0;
reg [23:0] wr_addr;
reg  [7:0] wr_data;
reg [20:0] rd_word;
reg [63:0] cache;
reg        cached = 0;

wire tape_owns = state != DRIVES;
wire drive_in_flight = |drive_beats;
wire drive_read = !tape_owns && !drive_in_flight && drv_ddram_rd && !DDRAM_BUSY;
wire drive_return = !tape_owns && (drive_in_flight || drive_read) && DDRAM_DOUT_READY;
wire [20:0] word_offset = (state == WRITE_BYTE) ? wr_addr[23:3] : rd_word;

assign drv_ddram_busy  = tape_owns || drive_in_flight || DDRAM_BUSY;
assign drv_ddram_ready = drive_return;
assign DDRAM_RD       = tape_owns ? (state == READ_WORD) : (!drive_in_flight && drv_ddram_rd);
assign DDRAM_WE       = tape_owns ? (state == WRITE_BYTE) : (!drive_in_flight && drv_ddram_we);
assign DDRAM_BURSTCNT = tape_owns ? 8'd1 : drv_ddram_burstcnt;
assign DDRAM_ADDR     = tape_owns ? TAP_BASE[31:3] + {8'd0, word_offset} : drv_ddram_addr;
assign DDRAM_DIN      = tape_owns ? {8{wr_data}} : drv_ddram_din;
assign DDRAM_BE       = tape_owns ? ((state == WRITE_BYTE) ? (8'h01 << wr_addr[2:0]) : 8'hFF) : drv_ddram_be;

assign store_wait  = pending;
assign fetch_valid = cached && (rd_word == fetch_addr[23:3]) && !pending && !store;
assign fetch_data  = cache[{fetch_addr[2:0], 3'b000} +: 8];

always @(posedge clk) begin
	// A drive can have RD low for the entire return burst. Wait through
	// all response gaps and never switch away from a stalled command.
	if (drive_read) drive_beats <= drv_ddram_burstcnt - {7'd0, drive_return};
	else if (drive_return) drive_beats <= drive_beats - 1'd1;

	// Finish any outstanding bus operation across a cassette restart.
	// Retagging the cache on a miss keeps a late reply local to its word.
	case (state)
		DRIVES: if (!drive_in_flight && !drv_ddram_rd && !drv_ddram_we) begin
			if (pending) state <= WRITE_BYTE;
			else if (fetch && !fetch_valid && !store) begin
				rd_word <= fetch_addr[23:3];
				cached <= 0;
				state <= READ_WORD;
			end
		end
		WRITE_BYTE: if (!DDRAM_BUSY) begin
			pending <= 0;
			state <= DRIVES;
		end
		READ_WORD: if (!DDRAM_BUSY) state <= WAIT_DATA;
		WAIT_DATA: ; // read data is independent of waitrequest
	endcase

	if (DDRAM_DOUT_READY && (state == WAIT_DATA || (state == READ_WORD && !DDRAM_BUSY))) begin
		cache <= DDRAM_DOUT;
		cached <= !pending;
		state <= DRIVES;
	end

	// Capture even if a disk burst or an earlier tape read is in flight.
	if (store && !pending) begin
		wr_addr <= store_addr;
		wr_data <= store_data;
		pending <= 1;
		cached <= 0;
	end
end

endmodule
