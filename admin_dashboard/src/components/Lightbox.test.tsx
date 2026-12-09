import { useState } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Lightbox } from './Lightbox';

/**
 * The real app mounts into `#root`, and Modal's inert guard works by marking
 * that element while a dialog is up, so the tests need one too.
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

/** A public photo: the Lightbox is handed the `<img>`, not a URL. */
const photo = <img alt="Reported photo" src="https://cdn.example.test/p.jpg" />;

function open(props: Partial<Parameters<typeof Lightbox>[0]> = {}) {
  const onClose = props.onClose ?? vi.fn();
  renderInRoot(
    <Lightbox isOpen onClose={onClose} title="Reported photo" caption="Uploaded by ada@example.test" {...props}>
      {photo}
    </Lightbox>,
  );
  return onClose;
}

describe('a closed Lightbox', () => {
  it('renders nothing at all', () => {
    renderInRoot(
      <Lightbox isOpen={false} onClose={vi.fn()} title="Reported photo" caption="A caption">
        {photo}
      </Lightbox>,
    );
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(screen.queryByAltText('Reported photo')).not.toBeInTheDocument();
    expect(screen.queryByText('A caption')).not.toBeInTheDocument();
  });
});

describe('an open Lightbox', () => {
  it('shows whatever image the caller gave it, under the title, above the caption', () => {
    open();
    const dialog = screen.getByRole('dialog');
    expect(dialog).toHaveAttribute('aria-label', 'Reported photo');
    expect(within(dialog).getByRole('heading', { name: 'Reported photo' })).toBeInTheDocument();
    expect(within(dialog).getByAltText('Reported photo')).toBeInTheDocument();
    expect(within(dialog).getByText('Uploaded by ada@example.test')).toBeInTheDocument();
  });

  it('leaves the caption out when there is none', () => {
    open({ caption: undefined });
    expect(screen.getByAltText('Reported photo')).toBeInTheDocument();
    expect(screen.queryByText('Uploaded by ada@example.test')).not.toBeInTheDocument();
  });
});

/**
 * A viewer has nothing to type in, so unlike the form modals it opts into
 * Escape -- the reason the prop exists at all.
 */
describe('closing a Lightbox', () => {
  it('closes on Escape', async () => {
    const press = userEvent.setup();
    const onClose = open();

    await press.keyboard('{Escape}');

    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('closes on a click on the backdrop around the picture', async () => {
    const press = userEvent.setup();
    const onClose = open();

    await press.click(document.querySelector('.modal-overlay')!);

    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('does not close when the press lands on the picture itself', async () => {
    // Modal closes on a mousedown whose target *is* the overlay. Dragging or
    // pressing on the photo you came to look at must not dismiss it.
    const press = userEvent.setup();
    const onClose = open();

    await press.click(screen.getByAltText('Reported photo'));
    await press.click(screen.getByText('Uploaded by ada@example.test'));

    expect(onClose).not.toHaveBeenCalled();
  });

  it('gives focus back to the thumbnail that opened it', async () => {
    function Page() {
      const [viewing, setViewing] = useState(false);
      return (
        <>
          <button onClick={() => setViewing(true)}>View photo</button>
          <Lightbox isOpen={viewing} onClose={() => setViewing(false)} title="Reported photo">
            {photo}
          </Lightbox>
        </>
      );
    }
    const press = userEvent.setup();
    renderInRoot(<Page />);
    const trigger = screen.getByRole('button', { name: /view photo/i });
    trigger.focus();

    await press.click(trigger);
    await screen.findByRole('dialog');
    expect(document.activeElement).not.toBe(trigger);

    await press.keyboard('{Escape}');

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    await waitFor(() => expect(document.activeElement).toBe(trigger));
  });
});
