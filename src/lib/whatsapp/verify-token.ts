import { encrypt } from './encryption';

/**
 * Encrypt a deliberate token replacement. A blank settings field is not a
 * request to clear the token: callers must omit the column on existing rows
 * rather than rewriting previously read ciphertext over a concurrent change.
 * For a new row, null means no token has been configured yet.
 */
export function encryptVerifyTokenReplacement(incoming?: string | null): string | null {
  const trimmed = incoming?.trim();
  return trimmed ? encrypt(trimmed) : null;
}
