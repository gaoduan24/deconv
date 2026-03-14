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
    parameter int unsigned Z_NUM      = 1,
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
    localparam int unsigned FOLD_O = N_OCH / P_OCH;
    localparam int unsigned KK = K * K;
    localparam int unsigned WEIGHT_DEPTH = FOLD_O * FOLD_I * KK;
    localparam int unsigned IN_WORDS = N_IH * N_IW * FOLD_I;

    typedef enum logic [1:0] {
        ST_LOAD,
        ST_REQ,
        ST_MAC,
        ST_WAIT_OUT
    } state_t;

    state_t state;

    logic [P_ICH*A_BIT-1:0] in_mem[0:IN_WORDS-1];
    logic [$clog2(IN_WORDS+1)-1:0] in_wr_ptr;

    logic [$clog2(N_OH+1)-1:0] cntr_oh;
    logic [$clog2(N_OW+1)-1:0] cntr_ow;
    logic [$clog2(FOLD_O+1)-1:0] cntr_fo;
    logic [$clog2(FOLD_I+1)-1:0] cntr_fi;
    logic [$clog2(K+1)-1:0] cntr_kh;
    logic [$clog2(K+1)-1:0] cntr_kw;

    logic tap_first;
    logic tap_last;
    logic last_outword;

    logic signed [$clog2(N_OH+K)+2:0] h_temp;
    logic signed [$clog2(N_OW+K)+2:0] w_temp;
    logic signed [$clog2(N_IH+K)+2:0] ih_calc;
    logic signed [$clog2(N_IW+K)+2:0] iw_calc;

    logic        issue_valid_pos;
    logic [P_ICH*A_BIT-1:0] issue_in_word;
    logic [$clog2(WEIGHT_DEPTH)-1:0] weight_addr;
    logic [P_OCH*P_ICH*W_BIT-1:0] weight_data;

    logic                   s1_valid_pos;
    logic                   s1_clr;
    logic                   s1_last_tap;
    logic                   s1_last_outword;
    logic [P_ICH*A_BIT-1:0] s1_in_word;

    logic [A_BIT-1:0] x_vec[P_ICH];
    logic signed [W_BIT-1:0] w_vec[P_OCH][P_ICH];
    logic signed [B_BIT-1:0] dot[P_OCH];
    logic signed [B_BIT-1:0] acc[P_OCH];
    logic signed [B_BIT-1:0] acc_next[P_OCH];

    logic [P_OCH*B_BIT-1:0] out_data_r;
    logic                   out_valid_r;
    logic                   frame_done_pending;

    rom #(
        .DWIDTH(P_OCH * P_ICH * W_BIT),
        .AWIDTH($clog2(WEIGHT_DEPTH)),
        .MEM_SIZE(WEIGHT_DEPTH),
        .INIT_FILE(W_FILE),
        .ROM_TYPE(W_ROM_TYPE)
    ) u_weight_rom (
        .clk  (clk),
        .ce0  (state == ST_REQ),
        .addr0(weight_addr),
        .q0   (weight_data)
    );

    assign tap_first = (cntr_kh == K - 1) && (cntr_kw == K - 1) && (cntr_fi == 0);
    assign tap_last = (cntr_kh == 0) && (cntr_kw == 0) && (cntr_fi == FOLD_I - 1);
    assign last_outword = (cntr_oh == N_OH - 1) && (cntr_ow == N_OW - 1) && (cntr_fo == FOLD_O - 1);

    always_comb begin
        h_temp = $signed({1'b0, cntr_oh}) - $signed({1'b0, cntr_kh}) + $signed(P);
        w_temp = $signed({1'b0, cntr_ow}) - $signed({1'b0, cntr_kw}) + $signed(P);
        ih_calc = h_temp / $signed(S);
        iw_calc = w_temp / $signed(S);

        issue_valid_pos = 1'b0;
        issue_in_word = '0;
        if ((h_temp >= 0) && (w_temp >= 0) &&
            ((h_temp % $signed(S)) == 0) && ((w_temp % $signed(S)) == 0) &&
            (ih_calc >= 0) && (ih_calc < N_IH) &&
            (iw_calc >= 0) && (iw_calc < N_IW)) begin
            issue_valid_pos = 1'b1;
            issue_in_word = in_mem[ih_calc * N_IW * FOLD_I + iw_calc * FOLD_I + cntr_fi];
        end
    end

    assign weight_addr = (cntr_fo * KK * FOLD_I) + (cntr_fi * KK) + (cntr_kh * K + cntr_kw);

    always_comb begin
        for (int i = 0; i < P_ICH; i++) begin
            x_vec[i] = s1_in_word[i*A_BIT+:A_BIT];
        end
    end

    always_comb begin
        for (int o = 0; o < P_OCH; o++) begin
            for (int i = 0; i < P_ICH; i++) begin
                w_vec[o][i] = weight_data[(P_ICH*o+i)*W_BIT+:W_BIT];
            end
        end
    end

    always_comb begin
        for (int o = 0; o < P_OCH; o++) begin
            dot[o] = '0;
            for (int i = 0; i < P_ICH; i++) begin
                dot[o] += $signed(x_vec[i]) * w_vec[o][i];
            end
        end
    end

    always_comb begin
        for (int o = 0; o < P_OCH; o++) begin
            if (s1_clr) begin
                if (s1_valid_pos) begin
                    acc_next[o] = dot[o];
                end else begin
                    acc_next[o] = '0;
                end
            end else begin
                if (s1_valid_pos) begin
                    acc_next[o] = acc[o] + dot[o];
                end else begin
                    acc_next[o] = acc[o];
                end
            end
        end
    end

    assign in_ready = (state == ST_LOAD);
    assign out_valid = out_valid_r;
    assign out_data = out_data_r;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= ST_LOAD;
            in_wr_ptr <= '0;
            cntr_oh <= '0;
            cntr_ow <= '0;
            cntr_fo <= '0;
            cntr_fi <= '0;
            cntr_kh <= K - 1;
            cntr_kw <= K - 1;
            s1_valid_pos <= 1'b0;
            s1_clr <= 1'b0;
            s1_last_tap <= 1'b0;
            s1_last_outword <= 1'b0;
            s1_in_word <= '0;
            out_data_r <= '0;
            out_valid_r <= 1'b0;
            frame_done_pending <= 1'b0;
            for (int o = 0; o < P_OCH; o++) begin
                acc[o] <= '0;
            end
        end else begin
            case (state)
                ST_LOAD: begin
                    out_valid_r <= 1'b0;
                    frame_done_pending <= 1'b0;
                    s1_valid_pos <= 1'b0;
                    s1_clr <= 1'b0;
                    s1_last_tap <= 1'b0;
                    s1_last_outword <= 1'b0;
                    if (in_valid) begin
                        in_mem[in_wr_ptr] <= in_data;
                        if (in_wr_ptr == IN_WORDS - 1) begin
                            in_wr_ptr <= '0;
                            cntr_oh <= '0;
                            cntr_ow <= '0;
                            cntr_fo <= '0;
                            cntr_fi <= '0;
                            cntr_kh <= K - 1;
                            cntr_kw <= K - 1;
                            state <= ST_REQ;
                        end else begin
                            in_wr_ptr <= in_wr_ptr + 1;
                        end
                    end
                end

                ST_REQ: begin
                    s1_valid_pos <= issue_valid_pos;
                    s1_clr <= tap_first;
                    s1_last_tap <= tap_last;
                    s1_last_outword <= last_outword;
                    s1_in_word <= issue_in_word;
                    state <= ST_MAC;
                end

                ST_MAC: begin
                    for (int o = 0; o < P_OCH; o++) begin
                        acc[o] <= acc_next[o];
                    end

                    if (cntr_fi == FOLD_I - 1) begin
                        cntr_fi <= '0;
                        if (cntr_kw == 0) begin
                            cntr_kw <= K - 1;
                            if (cntr_kh == 0) begin
                                cntr_kh <= K - 1;
                                if (cntr_fo == FOLD_O - 1) begin
                                    cntr_fo <= '0;
                                    if (cntr_ow == N_OW - 1) begin
                                        cntr_ow <= '0;
                                        if (cntr_oh == N_OH - 1) begin
                                            cntr_oh <= '0;
                                        end else begin
                                            cntr_oh <= cntr_oh + 1;
                                        end
                                    end else begin
                                        cntr_ow <= cntr_ow + 1;
                                    end
                                end else begin
                                    cntr_fo <= cntr_fo + 1;
                                end
                            end else begin
                                cntr_kh <= cntr_kh - 1;
                            end
                        end else begin
                            cntr_kw <= cntr_kw - 1;
                        end
                    end else begin
                        cntr_fi <= cntr_fi + 1;
                    end

                    if (s1_last_tap) begin
                        for (int o = 0; o < P_OCH; o++) begin
                            out_data_r[o*B_BIT+:B_BIT] <= acc_next[o];
                        end
                        out_valid_r <= 1'b1;
                        frame_done_pending <= s1_last_outword;
                        state <= ST_WAIT_OUT;
                    end else begin
                        state <= ST_REQ;
                    end
                end

                ST_WAIT_OUT: begin
                    if (out_valid_r && out_ready) begin
                        out_valid_r <= 1'b0;
                        if (frame_done_pending) begin
                            frame_done_pending <= 1'b0;
                            state <= ST_LOAD;
                        end else begin
                            state <= ST_REQ;
                        end
                    end
                end
            endcase
        end
    end

endmodule
