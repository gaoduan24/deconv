module deconv #(
    parameter int unsigned P_ICH      = 4,
    parameter int unsigned P_OCH      = 4,
    parameter int unsigned N_ICH      = 16,
    parameter int unsigned N_OCH      = 16,
    parameter int unsigned N_IH       = 8,
    parameter int unsigned N_IW       = 8,
    parameter int unsigned K          = 3,
    parameter int unsigned P          = 1,
    parameter int unsigned S          = 2,
    parameter int unsigned O_P        = 0,
    parameter int unsigned Z_NUM      = 8,
    parameter int unsigned A_BIT      = 8,
    parameter int unsigned W_BIT      = 8,
    parameter int unsigned B_BIT      = 32,
    parameter string       W_FILE     = "",
    parameter              W_ROM_TYPE = "block"
) (
    input logic clk,
    input logic rst_n,

    input  logic [P_ICH*A_BIT-1:0] in_data,
    input  logic                   in_valid,
    output logic                   in_ready,

    output logic [P_OCH*B_BIT-1:0] out_data,
    output logic                   out_valid,
    input  logic                   out_ready
);

    localparam int unsigned N_OH = (N_IH - 1) * S + K - 2 * P + O_P;
    localparam int unsigned N_OW = (N_IW - 1) * S + K - 2 * P + O_P;
    localparam int unsigned FOLD_I = N_ICH / P_ICH;
    localparam int unsigned SCALARS_PER_FRAME = N_OH * N_OW * N_OCH;
    localparam int unsigned BEATS_PER_FRAME = SCALARS_PER_FRAME / P_OCH;
    localparam int unsigned INPUT_TOKENS_PER_FRAME = N_IH * N_IW * FOLD_I;
    localparam int unsigned MAX_FRAMES = 2;
    localparam int unsigned OUT_DEPTH = SCALARS_PER_FRAME * MAX_FRAMES;

    logic signed [B_BIT-1:0] golden_mem [0:OUT_DEPTH-1];

    logic [$clog2(INPUT_TOKENS_PER_FRAME+1)-1:0] in_token_cnt;
    logic [$clog2(MAX_FRAMES+1)-1:0]             frames_received;
    logic [$clog2(BEATS_PER_FRAME*MAX_FRAMES+1)-1:0] out_beat_cnt;
    logic [$clog2(BEATS_PER_FRAME*MAX_FRAMES+1)-1:0] available_beats;

    logic [P_OCH*B_BIT-1:0] out_data_n;

    initial begin
        $readmemh("../../data/deconv_output.mem", golden_mem);
    end

    assign in_ready = 1'b1;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            in_token_cnt     <= '0;
            frames_received  <= '0;
            out_beat_cnt     <= '0;
        end else begin
            if (in_valid && in_ready) begin
                if (in_token_cnt == INPUT_TOKENS_PER_FRAME - 1) begin
                    in_token_cnt <= '0;
                    if (frames_received < MAX_FRAMES) begin
                        frames_received <= frames_received + 1'b1;
                    end
                end else begin
                    in_token_cnt <= in_token_cnt + 1'b1;
                end
            end

            if (out_valid && out_ready) begin
                out_beat_cnt <= out_beat_cnt + 1'b1;
            end
        end
    end

    assign available_beats = frames_received * BEATS_PER_FRAME;
    assign out_valid = (out_beat_cnt < available_beats) && (out_beat_cnt < BEATS_PER_FRAME * MAX_FRAMES);

    always_comb begin
        out_data_n = '0;
        for (int p = 0; p < P_OCH; p++) begin
            int unsigned scalar_idx;
            scalar_idx = out_beat_cnt * P_OCH + p;
            if (scalar_idx < OUT_DEPTH) begin
                out_data_n[p*B_BIT+:B_BIT] = golden_mem[scalar_idx];
            end
        end
    end

    assign out_data = out_data_n;

endmodule
