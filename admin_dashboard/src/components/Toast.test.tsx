import { afterEach, describe, expect, it } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { ToastProvider } from './Toast';
import { useToast } from './toast-context';
import { Modal } from './Modal';

function renderInRoot(ui: React.ReactElement) {
  const root = document.createElement('div');
  root.id = 'root';
  document.body.appendChild(root);
  return render(ui, { container: root, baseElement: document.body });
}

afterEach(() => {
  document.getElementById('root')?.remove();
});

function Raiser() {
  const toast = useToast();
  return <button onClick={() => toast.success('Saved')}>Save</button>;
}

const stack = () => document.querySelector('.toast-stack')!;

describe('the toast stack', () => {
  it('is announced', () => {
    // These messages are the only confirmation that a save worked, and
    // nothing was announcing them.
    renderInRoot(<ToastProvider><Raiser /></ToastProvider>);
    expect(stack()).toHaveAttribute('role', 'status');
    expect(stack()).toHaveAttribute('aria-live', 'polite');
  });

  /**
   * An open dialog marks the app root inert. The stack used to render inside
   * it, so a toast raised while a dialog stayed open was on screen but gone
   * from the accessibility tree.
   */
  it('stays outside the subtree an open dialog makes inert', async () => {
    const press = userEvent.setup();
    renderInRoot(
      <ToastProvider>
        <Modal isOpen onClose={() => {}} title="Report #1">
          <Raiser />
        </Modal>
      </ToastProvider>,
    );
    const root = document.getElementById('root')!;
    expect(root).toHaveAttribute('inert');

    await press.click(screen.getByRole('button', { name: /save/i }));

    expect(await screen.findByText('Saved')).toBeInTheDocument();
    expect(stack().parentElement).toBe(document.body);
    expect(root.contains(stack())).toBe(false);
  });
});
