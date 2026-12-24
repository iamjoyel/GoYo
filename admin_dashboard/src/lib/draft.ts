/** A picture uploaded and waiting for the message that will claim it. A token
 *  nothing claims is swept after a day, readable by nobody. */
export interface Attached { token: string; name: string }

/** What an admin has written and not sent. The reply and the note are kept
 *  apart, so switching between them can never turn one into the other. */
export interface Draft {
  text: string;
  note: string;
  files: Attached[];
  /** On its way. Kept here because the draft outlives the box: coming back to
   *  the words before the answer must not offer to send them again. */
  sending?: boolean;
}

export const EMPTY_DRAFT: Draft = { text: '', note: '', files: [] };

export type EditDraft = (patch: (was: Draft) => Draft) => void;

/** `SUPPORT_FILES_PER_MESSAGE`, mirrored: the server refuses a fourth after it
 *  has been picked and uploaded. */
export const FILES_PER_MESSAGE = 3;

/** `SUPPORT_MAX_LEN` and `CASE_NOTE_MAX`, both 2000 on the server. */
export const MESSAGE_MAX = 2000;

/** A photo case has two, one per traveller, and they must never be mixed. */
export interface CaseDrafts { reporter: Draft; owner: Draft }

export const EMPTY_CASE_DRAFTS: CaseDrafts = { reporter: EMPTY_DRAFT, owner: EMPTY_DRAFT };
