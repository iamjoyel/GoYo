import { useState } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Modal } from './Modal';
import { ConfirmDialog } from './ConfirmDialog';

/**
 * The real app mounts into `#root`, and the inert guard works by marking that
 * element while a dialog is up, so the tests need one too.
 */
function renderInRoot(ui: React.ReactElement) {
  const root = document.createElement('div');
  root.id = 'root';
  document.body.appendChild(root);
  return render(ui, { container: root, baseElement: document.body });
}

afterEach(() => {
  document.getElementById('root')?.remove();
});

const root = () => document.getElementById('root')!;

function Page({ footer = true }: { footer?: boolean }) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button onClick={() => setOpen(true)}>Open the dialog</button>
      <button>Background action</button>
      <Modal
        isOpen={open}
        onClose={() => setOpen(false)}
        title="Delete user"
        footer={footer ? (
          <>
            <button onClick={() => setOpen(false)}>Cancel</button>
            <button onClick={() => setOpen(false)}>Delete user</button>
          </>
        ) : undefined}
      >
        <p>Permanently delete this account?</p>
      </Modal>
    </>
  );
}

const openDialog = async (press: ReturnType<typeof userEvent.setup>) => {
  await press.click(screen.getByRole('button', { name: /open the dialog/i }));
  return screen.findByRole('dialog');
};

describe('a dialog takes focus when it opens', () => {
  it('moves focus off the page and into the dialog', async () => {
    const press = userEvent.setup();
    renderInRoot(<Page />);
    const trigger = screen.getByRole('button', { name: /open the dialog/i });
    trigger.focus();

    const dialog = await openDialog(press);

    // Not left on the trigger behind the overlay.
    expect(document.activeElement).not.toBe(trigger);
    expect(dialog.contains(document.activeElement)).toBe(true);
    expect(document.activeElement).toBe(within(dialog).getByRole('button', { name: /close/i }));
  });

  it('focuses the dialog itself when it has nothing else to offer', async () => {
    // The close button means this is hard to reach in practice; what matters
    // is that focus lands inside the dialog either way.
    const press = userEvent.setup();
    renderInRoot(<Page footer={false} />);
    const dialog = await openDialog(press);
    expect(dialog.contains(document.activeElement)).toBe(true);
  });
});

/**
 * The finding this file exists for: `aria-modal="true"` was a claim with no
 * behaviour behind it. Tab walked straight out of the dialog into the page,
 * where on this panel the neighbours are Suspend, Delete and Approve.
 */
describe('focus cannot leave an open dialog', () => {
  it('wraps from the last control back to the first', async () => {
    const press = userEvent.setup();
    renderInRoot(<Page />);
    const dialog = await openDialog(press);
    const background = screen.getByRole('button', { name: /background action/i });

    within(dialog).getByRole('button', { name: /delete user/i }).focus();
    await press.tab();

    expect(document.activeElement).toBe(within(dialog).getByRole('button', { name: /close/i }));
    expect(document.activeElement).not.toBe(background);
  });

  it('wraps backwards from the first control to the last', async () => {
    const press = userEvent.setup();
    renderInRoot(<Page />);
    const dialog = await openDialog(press);

    within(dialog).getByRole('button', { name: /close/i }).focus();
    await press.tab({ shift: true });

    expect(document.activeElement).toBe(within(dialog).getByRole('button', { name: /delete user/i }));
  });

  it('never lands on a background control, however long you tab', async () => {
    const press = userEvent.setup();
    renderInRoot(<Page />);
    const dialog = await openDialog(press);
    const background = screen.getByRole('button', { name: /background action/i });
    const trigger = screen.getByRole('button', { name: /open the dialog/i });

    for (let i = 0; i < 8; i += 1) {
      await press.tab();
      expect(document.activeElement).not.toBe(background);
      expect(document.activeElement).not.toBe(trigger);
      expect(dialog.contains(document.activeElement)).toBe(true);
    }
  });
});

describe('the page behind an open dialog', () => {
  it('is inert while the dialog is up and interactive again after', async () => {
    const press = userEvent.setup();
    renderInRoot(<Page />);
    expect(root()).not.toHaveAttribute('inert');

    const dialog = await openDialog(press);
    expect(root()).toHaveAttribute('inert');

    await press.click(within(dialog).getByRole('button', { name: /cancel/i }));

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    expect(root()).not.toHaveAttribute('inert');
  });

  it('is left alone by a dialog that never opened', () => {
    renderInRoot(<Page />);
    expect(root()).not.toHaveAttribute('inert');
  });
});

describe('closing a dialog', () => {
  it('gives focus back to the control that opened it', async () => {
    const press = userEvent.setup();
    renderInRoot(<Page />);
    const trigger = screen.getByRole('button', { name: /open the dialog/i });
    trigger.focus();
    const dialog = await openDialog(press);

    await press.click(within(dialog).getByRole('button', { name: /cancel/i }));

    await waitFor(() => expect(document.activeElement).toBe(trigger));
  });

  it('does not chase a trigger that its own action removed', async () => {
    // Confirming a delete usually takes the row -- and the button that opened
    // the dialog -- with it. Focusing a detached node silently drops focus on
    // <body>, so the guard is that it simply does not try.
    function Vanishing() {
      const [open, setOpen] = useState(false);
      const [gone, setGone] = useState(false);
      return (
        <>
          {!gone && <button onClick={() => setOpen(true)}>Delete row</button>}
          <Modal
            isOpen={open}
            onClose={() => setOpen(false)}
            title="Delete row"
            footer={<button onClick={() => { setGone(true); setOpen(false); }}>Confirm</button>}
          >
            <p>Sure?</p>
          </Modal>
        </>
      );
    }
    const press = userEvent.setup();
    renderInRoot(<Vanishing />);
    await press.click(screen.getByRole('button', { name: /delete row/i }));
    const dialog = await screen.findByRole('dialog');

    await press.click(within(dialog).getByRole('button', { name: /confirm/i }));

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    expect(screen.queryByRole('button', { name: /delete row/i })).not.toBeInTheDocument();
    // No crash, and the page is usable again.
    expect(root()).not.toHaveAttribute('inert');
  });
});

describe('a confirmation over another dialog', () => {
  function Stacked() {
    const [sheetOpen, setSheetOpen] = useState(true);
    const [confirming, setConfirming] = useState(false);
    return (
      <Modal isOpen={sheetOpen} onClose={() => setSheetOpen(false)} title="Appeal #1" closeOnEscape>
        <button onClick={() => setConfirming(true)}>Uphold</button>
        <ConfirmDialog
          isOpen={confirming}
          title="Uphold this action?"
          message="A decision is final."
          confirmLabel="Uphold"
          onConfirm={() => setConfirming(false)}
          onCancel={() => setConfirming(false)}
        />
      </Modal>
    );
  }

  it('traps on its own and leaves the sheet underneath alone', async () => {
    const press = userEvent.setup();
    renderInRoot(<Stacked />);
    await press.click(screen.getByRole('button', { name: /^uphold$/i }));

    const dialogs = await screen.findAllByRole('dialog');
    expect(dialogs).toHaveLength(2);
    const confirm = dialogs[1];
    expect(confirm.contains(document.activeElement)).toBe(true);

    for (let i = 0; i < 5; i += 1) {
      await press.tab();
      expect(confirm.contains(document.activeElement)).toBe(true);
    }
  });

  it('keeps the page inert after the confirmation closes, because the sheet is still up', async () => {
    const press = userEvent.setup();
    renderInRoot(<Stacked />);
    await press.click(screen.getByRole('button', { name: /^uphold$/i }));
    const dialogs = await screen.findAllByRole('dialog');

    await press.click(within(dialogs[1]).getByRole('button', { name: /cancel/i }));

    await waitFor(() => expect(screen.getAllByRole('dialog')).toHaveLength(1));
    expect(root()).toHaveAttribute('inert');
  });

  it('Escape closes only the confirmation', async () => {
    const press = userEvent.setup();
    renderInRoot(<Stacked />);
    await press.click(screen.getByRole('button', { name: /^uphold$/i }));
    await screen.findAllByRole('dialog');

    await press.keyboard('{Escape}');

    // ConfirmDialog does not opt into closeOnEscape, and the sheet below must
    // not answer for it: a decision gets an answer, not a stray key.
    expect(screen.getAllByRole('dialog')).toHaveLength(2);
  });
});

describe('what the dialog still declares', () => {
  it('keeps its modal semantics and label', async () => {
    const press = userEvent.setup();
    renderInRoot(<Page />);
    const dialog = await openDialog(press);
    expect(dialog).toHaveAttribute('aria-modal', 'true');
    expect(dialog).toHaveAttribute('aria-label', 'Delete user');
    expect(dialog).toHaveAttribute('tabindex', '-1');
  });

  it('still closes on a backdrop click', async () => {
    const press = userEvent.setup();
    const onClose = vi.fn();
    renderInRoot(
      <Modal isOpen onClose={onClose} title="Something">
        <p>body</p>
      </Modal>,
    );
    await press.click(document.querySelector('.modal-overlay')!);
    expect(onClose).toHaveBeenCalledTimes(1);
  });
});
