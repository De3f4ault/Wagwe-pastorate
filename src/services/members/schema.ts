import { z } from "zod";

export const memberApplicationSchema = z.object({
  fullName: z.string().trim().min(2, "Full name is required").max(120),
  phone: z
    .string()
    .trim()
    .regex(/^(2547\d{8}|07\d{8}|\+2547\d{8})$/, "Enter a valid Kenyan phone number"),
  email: z.string().trim().email("Invalid email").optional().or(z.literal("")),
  notes: z.string().trim().max(500).optional(),
});

export type MemberApplicationInput = z.infer<typeof memberApplicationSchema>;
