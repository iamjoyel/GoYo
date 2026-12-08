/** The Previous/Next footer under a list. `noun` is the singular. */
export function Pagination({ page, pageSize, total, noun, onPage }: {
  page: number; pageSize: number; total: number; noun: string; onPage: (page: number) => void;
}) {
  return (
    <div className="pagination">
      <span>
        {/* "Showing 0–0 of 0 users" and "1–1 of 1 users" both read badly;
            the range is only meaningful once there is more than one. */}
        {total === 0
          ? `No ${noun}s to show`
          : total === 1
            ? `1 ${noun}`
            : `Showing ${(page - 1) * pageSize + 1}–${Math.min(page * pageSize, total)} of ${total} ${noun}s`}
      </span>
      <div className="pages">
        <button className="btn btn-ghost btn-sm" disabled={page <= 1} onClick={() => onPage(page - 1)}>
          Previous
        </button>
        <button className="btn btn-ghost btn-sm" disabled={page * pageSize >= total} onClick={() => onPage(page + 1)}>
          Next
        </button>
      </div>
    </div>
  );
}
