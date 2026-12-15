import { z } from "zod";

export const childrenRegistrationSchema = z.object({
  childName: z.string().trim().min(2, "Child's name is required").max(120),
  dob: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Date of birth must be YYYY-MM-DD"),
  guardianName: z.string().trim().min(2, "Guardian's name is required").max(120),
  guardianPhone: z
    .string()
    .trim()
    .regex(/^(2547\d{8}|07\d{8}|\+2547\d{8})$/, "Enter a valid Kenyan phone number"),
  notes: z.string().trim().max(500).optional(),
});

export type ChildrenRegistrationInput = z.infer<typeof childrenRegistrationSchema>;
