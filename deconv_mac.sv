module mac_array #(
    parameter int unsigned P_ICH = 4,
    parameter int unsigned A_BIT = 8,
    parameter int unsigned W_BIT = 8,
    parameter int unsigned B_BIT = 32
) (
    input  logic                    clk,
    input  logic                    rst_n,
    input  logic                    en,
    input  logic                    dat_vld,
    input  logic                    clr,
    input  logic        [A_BIT-1:0] x_vec  [P_ICH],
    input  logic signed [W_BIT-1:0] w_vec  [P_ICH],
    output logic signed [B_BIT-1:0] acc
);

    logic signed [B_BIT-1:0] dot_sum;
    logic signed [B_BIT-1:0] acc_r;

    always_comb begin
        dot_sum = '0;
        for (int i = 0; i < P_ICH; i++) begin
            dot_sum += $signed(x_vec[i]) * w_vec[i];
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_r <= '0;
        end else if (en) begin
            if (clr) begin
                if (dat_vld) begin
                    acc_r <= dot_sum;
                end else begin
                    acc_r <= '0;
                end
            end else if (dat_vld) begin
                acc_r <= acc_r + dot_sum;
            end
        end
    end

    assign acc = acc_r;

endmodule

