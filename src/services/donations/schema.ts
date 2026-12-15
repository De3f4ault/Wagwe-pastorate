import { z } from "zod";

export const initiateMpesaSchema = z.object({
  fundId: z.string().uuid(),
  amount: z.number().int().min(10).max(150000),
  phone: z
    .string()
    .regex(/^2547\d{8}$/, "Phone must be in format 2547XXXXXXXX"),
  donorName: z.string().trim().min(2).max(120).optional(),
});

export type InitiateMpesaInput = z.infer<typeof initiateMpesaSchema>;
