import { describe, expect, it } from 'vitest';

import { decrypt } from './encryption';
import { encryptVerifyTokenReplacement } from './verify-token';

describe('encryptVerifyTokenReplacement', () => {
  it('encrypts a replacement after trimming surrounding whitespace', () => {
    const out = encryptVerifyTokenReplacement('  replacement-token  ');
    expect(out).not.toBeNull();
    expect(decrypt(out!)).toBe('replacement-token');
  });

  it.each([undefined, null, '', '   '])(
    'returns no replacement for incoming %j',
    (incoming) => {
      expect(encryptVerifyTokenReplacement(incoming)).toBeNull();
    }
  );
});
