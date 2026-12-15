import { describe, expect, it } from "vitest";
import { initiateMpesaSchema } from "../src/services/donations/schema";

describe("initiateMpesaSchema", () => {
  it("accepts valid Kenyan M-Pesa payload", () => {
    const result = initiateMpesaSchema.safeParse({
      fundId: "550e8400-e29b-41d4-a716-446655440000",
      amount: 500,
      phone: "254712345678",
      donorName: "Jane Doe",
    });
    expect(result.success).toBe(true);
  });

  it("rejects malformed phone numbers", () => {
    const result = initiateMpesaSchema.safeParse({
      fundId: "550e8400-e29b-41d4-a716-446655440000",
      amount: 500,
      phone: "0712345678",
    });
    expect(result.success).toBe(false);
  });
});
