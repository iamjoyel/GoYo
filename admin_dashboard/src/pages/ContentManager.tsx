import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { ChangeEvent } from 'react';
import { Plus, Edit2, Trash2, Save, Image as ImageIcon, Upload, X, Search, MapPin, Star, Wand2, ListChecks } from 'lucide-react';
import { api, imageUrl, errorMessage } from '../api';
import type { Highlight, Destination, HomeConfig, Place } from '../api';
import { Modal } from '../components/Modal';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { useToast } from '../components/toast-context';
import { LoadError } from '../components/LoadError';
import { Thumb } from '../components/Thumb';

/** The four things this page loads, each of which can fail on its own. */
type Section = 'highlights' | 'destinations' | 'config' | 'places';
const NO_ERRORS: Record<Section, string> = {
  highlights: '', destinations: '', config: '', places: '',
};

export function ContentManager() {
  const toast = useToast();

  const [highlights, setHighlights] = useState<Highlight[]>([]);
  const [destinations, setDestinations] = useState<Destination[]>([]);
  const [config, setConfig] = useState<HomeConfig>({ hero_title: '', hero_subtitle: '', categories: [], hero_image: '' });
  const [categoryInput, setCategoryInput] = useState('');
  const [savingConfig, setSavingConfig] = useState(false);
  const [loading, setLoading] = useState(true);
  /**
   * Which of the four loads failed, remembered per section.
   *
   * Three of them were discarded with `.catch(() => {})`, so an outage drew
   * "No highlights yet." and "No destinations yet." -- a network failure
   * stated as a fact about the content. That is the defect finding F6 fixed
   * across five other pages; this one was missed.
   *
   * The configuration is the dangerous one. `config` falls back to empty
   * strings and an empty category list, and `api.saveConfig` is a full PUT of
   * that object, so a failed load left a form that looked like real, empty
   * content and would write the blanks over the live home page -- hero title,
   * subtitle, categories and image -- for every traveller in the app. Both
   * Save changes and the one-click destinations toggle did it.
   *
   * Per section rather than one flag, so a single failed request does not make
   * the other three claim they failed too.
   */
  const [errors, setErrors] = useState<Record<Section, string>>(NO_ERRORS);

  // Null while the configuration is unknown, so the destinations toggle
  // highlights neither side instead of showing Manual as the live setting.
  const destMode = errors.config ? null : (config.dest_mode ?? 'manual');

  const [hlModal, setHlModal] = useState(false);
  const [hlForm, setHlForm] = useState<Partial<Highlight>>({});
  const [destModal, setDestModal] = useState(false);
  const [destForm, setDestForm] = useState<Partial<Destination>>({});
  const [deleteTarget, setDeleteTarget] = useState<{ kind: 'highlight' | 'destination'; item: Highlight | Destination } | null>(null);

  // Highlights are picked from the added spots — searchable place picker.
  const [places, setPlaces] = useState<Place[]>([]);
  const [placeQuery, setPlaceQuery] = useState('');
  const [savingDestMode, setSavingDestMode] = useState(false);

  // Retry is offered in up to three panels at once, all calling the same
  // fetchData, so two batches can be in flight together. Without this the
  // slower one wins: a batch that failed could land after a batch that
  // succeeded and put a LoadError back over data already on screen, taking
  // the Save button with it. Only the newest batch may write. Same device as
  // Safety.tsx's requestSeq.
  const requestSeq = useRef(0);
  // The spots are only for picking from and nothing here changes them, so
  // they load once: all of them are about 6 MB, and a batch follows every save.
  const placesLoaded = useRef(false);

  const fetchData = useCallback(() => {
    // Nothing is set before the requests go out: this runs straight from an
    // effect, and a synchronous setState there cascades renders (the
    // react-hooks/set-state-in-effect rule Users.tsx spells out). Both
    // outcomes settle in their own callback instead.
    const seq = ++requestSeq.current;
    const failures: string[] = [];
    const settle = <T,>(
      key: Section, fallback: string, req: Promise<T>, apply: (value: T) => void,
    ) => req.then(
      value => {
        if (seq !== requestSeq.current) return;
        apply(value);
        setErrors(e => (e[key] ? { ...e, [key]: '' } : e));
      },
      (err: unknown) => {
        if (seq !== requestSeq.current) return;
        const msg = errorMessage(err, fallback);
        failures.push(msg);
        setErrors(e => ({ ...e, [key]: msg }));
      },
    );
    // Not returned: useEffect(fetchData) wants void, not a promise.
    void Promise.all([
      settle('highlights', 'Failed to load highlights', api.getHighlights(), setHighlights),
      settle('destinations', 'Failed to load destinations', api.getDestinations(), setDestinations),
      settle('config', 'Failed to load the home page configuration', api.getConfig(), setConfig),
      placesLoaded.current || settle('places', 'Failed to load the added spots', api.getPlaces(), list => {
        placesLoaded.current = true;
        setPlaces(list);
      }),
    ]).then(() => {
      if (seq !== requestSeq.current) return;
      setLoading(false);
      // One toast for the batch: four of them stacked for a single outage is
      // noise, and the panels now carry the detail anyway.
      if (failures.length === 1) toast.error(failures[0]);
      else if (failures.length > 1) toast.error('Parts of this page could not be loaded');
    });
  }, [toast]);

  useEffect(fetchData, [fetchData]);

  const retry = () => { setLoading(true); fetchData(); };

  const placeById = useCallback(
    (id?: number | null) => places.find(p => p.id === id),
    [places],
  );

  const matchingPlaces = useMemo(() => {
    const q = placeQuery.trim().toLowerCase();
    const approved = places.filter(p => (p.status ?? 'approved') === 'approved');
    if (!q) return approved.slice(0, 8);
    return approved.filter(p => p.place_name.toLowerCase().includes(q)).slice(0, 8);
  }, [places, placeQuery]);

  const upload = async (e: ChangeEvent<HTMLInputElement>, apply: (url: string) => void) => {
    const file = e.target.files?.[0];
    if (!file) return;
    try {
      const res = await api.uploadImage(file);
      apply(res.url);
      toast.success('Image uploaded');
    } catch (err) {
      toast.error(errorMessage(err, 'Upload failed'));
    }
  };

  // ----- Config -----
  const saveConfig = () => {
    // Never PUT the empty defaults over the live home page. The button is
    // hidden while the configuration is unknown; this is the guard that does
    // not depend on the markup staying that way.
    if (errors.config) return;
    setSavingConfig(true);
    api.saveConfig(config)
      .then(() => toast.success('Home page configuration saved'))
      .catch(err => toast.error(errorMessage(err)))
      .finally(() => setSavingConfig(false));
  };

  const addCategory = () => {
    const val = categoryInput.trim();
    if (!val) return;
    if (config.categories.includes(val)) {
      toast.error('Category already exists');
      return;
    }
    setConfig({ ...config, categories: [...config.categories, val] });
    setCategoryInput('');
  };

  // ----- Highlights -----
  const openHl = (hl: Highlight | null = null) => {
    setHlForm(hl ? { ...hl } : { title: '', active: true, image_url: '', place_id: null });
    setPlaceQuery('');
    setHlModal(true);
  };

  const pickHighlightPlace = (p: Place) => {
    setHlForm(f => ({
      ...f,
      place_id: p.id,
      // Pre-fill from the spot; the admin can still tweak the title.
      title: f.title?.trim() ? f.title : p.place_name,
      image_url: f.image_url || p.image_url || '',
    }));
  };

  const saveHighlight = () => {
    if (!hlForm.place_id) {
      toast.error('Pick a spot for this highlight — search the added spots below');
      return;
    }
    if (!hlForm.title?.trim()) {
      toast.error('Title is required');
      return;
    }
    const req = hlForm.id ? api.updateHighlight(hlForm.id, hlForm) : api.createHighlight(hlForm);
    req.then(() => {
      toast.success(hlForm.id ? 'Highlight updated' : 'Highlight created');
      setHlModal(false);
      fetchData();
    }).catch(err => toast.error(errorMessage(err)));
  };

  // ----- Top Destinations mode -----
  const setDestMode = (mode: 'manual' | 'auto') => {
    // This PUTs the whole configuration, so one click on a toggle would wipe
    // the hero and the categories if the load had failed. Same guard as
    // saveConfig, for the same reason.
    if (errors.config) return;
    if (config.dest_mode === mode) return;
    setSavingDestMode(true);
    api.saveConfig({ ...config, dest_mode: mode })
      .then(() => {
        setConfig(c => ({ ...c, dest_mode: mode }));
        toast.success(mode === 'auto'
          ? 'Automatic — travellers now see the top 5 rated spots in their country'
          : 'Manual — travellers see the curated list below');
      })
      .catch(err => toast.error(errorMessage(err)))
      .finally(() => setSavingDestMode(false));
  };

  const toggleHighlight = (id: number) => {
    api.toggleHighlight(id).then(fetchData).catch(err => toast.error(errorMessage(err)));
  };

  // ----- Destinations -----
  const openDest = (dest: Destination | null = null) => {
    setDestForm(dest ? { ...dest } : { title: '', price: '', image_url: '' });
    setDestModal(true);
  };

  const saveDestination = () => {
    if (!destForm.title?.trim() || !destForm.price?.trim()) {
      toast.error('Title and price are required');
      return;
    }
    const req = destForm.id ? api.updateDestination(destForm.id, destForm) : api.createDestination(destForm);
    req.then(() => {
      toast.success(destForm.id ? 'Destination updated' : 'Destination created');
      setDestModal(false);
      fetchData();
    }).catch(err => toast.error(errorMessage(err)));
  };

  // ----- Delete -----
  const confirmDelete = () => {
    if (!deleteTarget) return;
    const { kind, item } = deleteTarget;
    const req = kind === 'highlight' ? api.deleteHighlight(item.id) : api.deleteDestination(item.id);
    req.then(() => {
      toast.success(`${kind === 'highlight' ? 'Highlight' : 'Destination'} deleted`);
      setDeleteTarget(null);
      fetchData();
    }).catch(err => {
      toast.error(errorMessage(err));
      setDeleteTarget(null);
    });
  };

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Content Manager</h1>
          <p>Control what travelers see on the app home page.</p>
        </div>
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(340px, 1fr))', gap: 16 }}>
        {/* Home configuration */}
        <div className="panel" style={{ gridColumn: '1 / -1' }}>
          <div className="panel-head">
            <h2>Home Page Configuration</h2>
            {/* No Save button while the configuration is unknown: the fields
                below would be showing their empty defaults, and saving is a
                full PUT that would write those blanks over the live page. */}
            {!errors.config && (
              <button className="btn btn-primary btn-sm" onClick={saveConfig} disabled={savingConfig || loading}>
                <Save size={15} /> {savingConfig ? 'Saving…' : 'Save changes'}
              </button>
            )}
          </div>
          {loading ? <div className="spinner" /> : errors.config ? (
            <LoadError message={errors.config} onRetry={retry} />
          ) : (
          <div className="panel-body">
            <div className="grid-2">
              <div>
                <div className="field">
                  <label>Hero title</label>
                  <input className="input" value={config.hero_title} onChange={e => setConfig({ ...config, hero_title: e.target.value })} />
                </div>
                <div className="field">
                  <label>Hero subtitle</label>
                  <textarea className="input" rows={3} value={config.hero_subtitle} onChange={e => setConfig({ ...config, hero_subtitle: e.target.value })} />
                </div>
                <div className="field" style={{ marginBottom: 0 }}>
                  <label>Featured categories</label>
                  <div style={{ display: 'flex', gap: 8 }}>
                    <input
                      className="input"
                      value={categoryInput}
                      placeholder="Add a category…"
                      onChange={e => setCategoryInput(e.target.value)}
                      onKeyDown={e => { if (e.key === 'Enter') { e.preventDefault(); addCategory(); } }}
                    />
                    <button className="btn btn-ghost" onClick={addCategory}><Plus size={15} /></button>
                  </div>
                  <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8, marginTop: 10 }}>
                    {config.categories.map((cat: string) => (
                      <span key={cat} className="chip">
                        {cat}
                        <button onClick={() => setConfig({ ...config, categories: config.categories.filter((c: string) => c !== cat) })}>
                          <X size={13} />
                        </button>
                      </span>
                    ))}
                  </div>
                </div>
              </div>
              <div>
                <div className="field" style={{ marginBottom: 0 }}>
                  <label>Hero image</label>
                  {config.hero_image ? (
                    <img
                      src={imageUrl(config.hero_image)}
                      alt="Hero"
                      style={{ width: '100%', height: 160, objectFit: 'cover', borderRadius: 'var(--radius-sm)', marginBottom: 10, border: '1px solid var(--border)' }}
                    />
                  ) : (
                    <div className="thumb-placeholder" style={{ width: '100%', height: 160, marginBottom: 10 }}>
                      <ImageIcon size={28} />
                    </div>
                  )}
                  <label className="file-drop">
                    <Upload size={15} style={{ verticalAlign: '-2px', marginRight: 6 }} />
                    Upload a new hero image
                    <input type="file" accept="image/*" onChange={e => upload(e, url => setConfig({ ...config, hero_image: url }))} />
                  </label>
                </div>
              </div>
            </div>
          </div>
          )}
        </div>

        {/* Highlights */}
        <div className="panel">
          <div className="panel-head">
            <h2>App Highlights</h2>
            <button className="btn btn-ghost btn-sm" onClick={() => openHl()}><Plus size={15} /> Add</button>
          </div>
          {loading ? (
            <div className="spinner" />
          ) : errors.highlights ? (
            <LoadError message={errors.highlights} onRetry={retry} />
          ) : highlights.length === 0 ? (
            <div className="empty-state">No highlights yet.</div>
          ) : (
            <div className="panel-scroll">
            {highlights.map(item => (
              <div key={item.id} className="list-row">
                {item.image_url
                  ? <Thumb path={item.image_url} alt={item.title} />
                  : <div className="thumb-placeholder"><ImageIcon size={20} /></div>}
                <div className="grow">
                  <div className="title">{item.title}</div>
                  {item.place_id != null && (
                    <div className="sub" style={{ display: 'flex', alignItems: 'center', gap: 4 }}>
                      <MapPin size={12} />
                      {placeById(item.place_id)?.place_name ?? `Spot #${item.place_id}`}
                    </div>
                  )}
                  <button
                    className={`badge ${item.active ? 'badge-success' : 'badge-neutral'}`}
                    style={{ border: 'none', cursor: 'pointer', marginTop: 4 }}
                    title="Click to toggle visibility"
                    onClick={() => toggleHighlight(item.id)}
                  >
                    {item.active ? 'Live' : 'Draft'}
                  </button>
                </div>
                <button className="icon-btn" onClick={() => openHl(item)}><Edit2 size={15} /></button>
                <button className="icon-btn danger" onClick={() => setDeleteTarget({ kind: 'highlight', item })}><Trash2 size={15} /></button>
              </div>
            ))}
            </div>
          )}
        </div>

        {/* Destinations */}
        <div className="panel">
          <div className="panel-head">
            <h2>Top Destinations</h2>
            <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              {/* Dead while the configuration is unknown, and showing neither
                  side as live: `destMode` is null then, so this reports what
                  was loaded rather than what the defaults happen to be. Each
                  click is a full PUT of the configuration. */}
              <div style={{ display: 'inline-flex', border: '1px solid var(--border)', borderRadius: 8, overflow: 'hidden' }}>
                <button
                  className="btn btn-sm"
                  disabled={savingDestMode || loading || !!errors.config}
                  onClick={() => setDestMode('auto')}
                  style={{
                    borderRadius: 0, border: 'none',
                    background: destMode === 'auto' ? 'var(--accent)' : 'transparent',
                    color: destMode === 'auto' ? '#fff' : 'var(--muted)',
                  }}
                  title={errors.config
                    ? 'The home page configuration could not be loaded, so this cannot be changed'
                    : 'The app shows each traveller the top 5 rated spots in their country'}
                >
                  <Wand2 size={13} /> Automatic
                </button>
                <button
                  className="btn btn-sm"
                  disabled={savingDestMode || loading || !!errors.config}
                  onClick={() => setDestMode('manual')}
                  style={{
                    borderRadius: 0, border: 'none',
                    background: destMode === 'manual' ? 'var(--accent)' : 'transparent',
                    color: destMode === 'manual' ? '#fff' : 'var(--muted)',
                  }}
                  title={errors.config
                    ? 'The home page configuration could not be loaded, so this cannot be changed'
                    : 'Travellers see the curated list below'}
                >
                  <ListChecks size={13} /> Manual
                </button>
              </div>
              <button className="btn btn-ghost btn-sm" onClick={() => openDest()}><Plus size={15} /> Add</button>
            </div>
          </div>
          {destMode === 'auto' && (
            <div style={{
              margin: '0 16px 12px', padding: '10px 12px', fontSize: '0.8rem',
              // --accent-soft is not a token here; --accent-tint is.
              background: 'var(--accent-tint)',
              border: '1px solid var(--border)', borderRadius: 8, color: 'var(--muted)',
            }}>
              <strong style={{ color: 'var(--text)' }}>Automatic mode is on.</strong>{' '}
              Each traveller sees the top 5 rated spots in their own country, detected from
              their live location or their profile address. The manual list below is only
              used as a fallback when the country can't be determined.
            </div>
          )}
          {loading ? (
            <div className="spinner" />
          ) : errors.destinations ? (
            <LoadError message={errors.destinations} onRetry={retry} />
          ) : destinations.length === 0 ? (
            <div className="empty-state">No destinations yet.</div>
          ) : (
            <div className="panel-scroll">
            {destinations.map(item => (
              <div key={item.id} className="list-row">
                {item.image_url
                  ? <Thumb path={item.image_url} alt={item.title} />
                  : <div className="thumb-placeholder"><ImageIcon size={20} /></div>}
                <div className="grow">
                  <div className="title">{item.title}</div>
                  <div className="sub">{item.price}</div>
                </div>
                <button className="icon-btn" onClick={() => openDest(item)}><Edit2 size={15} /></button>
                <button className="icon-btn danger" onClick={() => setDeleteTarget({ kind: 'destination', item })}><Trash2 size={15} /></button>
              </div>
            ))}
            </div>
          )}
        </div>
      </div>

      {/* Highlight modal — a highlight is one of the added spots. */}
      <Modal
        isOpen={hlModal}
        onClose={() => setHlModal(false)}
        title={hlForm.id ? 'Edit highlight' : 'Add highlight'}
        footer={
          <>
            <button className="btn btn-ghost" onClick={() => setHlModal(false)}>Cancel</button>
            <button className="btn btn-primary" onClick={saveHighlight} disabled={!hlForm.place_id}>
              Save highlight
            </button>
          </>
        }
      >
        <div className="field">
          <label>Spot</label>
          {hlForm.place_id ? (
            <div className="list-row" style={{ padding: '8px 10px', border: '1px solid var(--border)', borderRadius: 8 }}>
              {placeById(hlForm.place_id)?.image_url
                ? <Thumb path={placeById(hlForm.place_id)!.image_url!} />
                : <div className="thumb-placeholder"><MapPin size={18} /></div>}
              <div className="grow">
                <div className="title">{placeById(hlForm.place_id)?.place_name ?? `Spot #${hlForm.place_id}`}</div>
                <div className="sub">Tapping the highlight opens this spot on the Explore map</div>
              </div>
              <button className="icon-btn" title="Change spot" onClick={() => setHlForm(f => ({ ...f, place_id: null }))}>
                <X size={15} />
              </button>
            </div>
          ) : (
            <>
              <div className="input-icon-wrap">
                <Search size={15} />
                <input
                  className="input"
                  autoFocus
                  value={placeQuery}
                  onChange={e => setPlaceQuery(e.target.value)}
                  placeholder="Search the added spots…"
                />
              </div>
              <div style={{ marginTop: 8, maxHeight: 220, overflowY: 'auto', border: '1px solid var(--border)', borderRadius: 8 }}>
                {errors.places ? (
                  <div className="empty-state" style={{ padding: 16 }}>
                    The added spots could not be loaded, so there is nothing to pick from here.
                  </div>
                ) : matchingPlaces.length === 0 ? (
                  <div className="empty-state" style={{ padding: 16 }}>No spots match your search.</div>
                ) : (
                  matchingPlaces.map(p => (
                    <div
                      key={p.id}
                      className="list-row"
                      style={{ cursor: 'pointer', padding: '8px 10px' }}
                      onClick={() => pickHighlightPlace(p)}
                    >
                      {p.image_url
                        ? <Thumb path={p.image_url} />
                        : <div className="thumb-placeholder"><MapPin size={18} /></div>}
                      <div className="grow">
                        <div className="title">{p.place_name}</div>
                        <div className="sub" style={{ display: 'flex', alignItems: 'center', gap: 4 }}>
                          <Star size={11} /> {p.num_ratings > 0 ? p.rating.toFixed(1) : 'No ratings yet'}
                        </div>
                      </div>
                    </div>
                  ))
                )}
              </div>
            </>
          )}
        </div>
        <div className="field">
          <label>Title shown on the card</label>
          <input className="input" value={hlForm.title || ''} onChange={e => setHlForm({ ...hlForm, title: e.target.value })} placeholder="e.g. Summer in Santorini" />
        </div>
        <div className="field" style={{ marginBottom: 0 }}>
          <label>Image (defaults to the spot's photo)</label>
          {hlForm.image_url && (
            <img src={imageUrl(hlForm.image_url)} alt="" style={{ width: '100%', height: 140, objectFit: 'cover', borderRadius: 'var(--radius-sm)', marginBottom: 10 }} />
          )}
          <label className="file-drop">
            <Upload size={15} style={{ verticalAlign: '-2px', marginRight: 6 }} />
            {hlForm.image_url ? 'Replace image' : 'Upload image'}
            <input type="file" accept="image/*" onChange={e => upload(e, url => setHlForm(f => ({ ...f, image_url: url })))} />
          </label>
        </div>
      </Modal>

      {/* Destination modal */}
      <Modal
        isOpen={destModal}
        onClose={() => setDestModal(false)}
        title={destForm.id ? 'Edit destination' : 'Add destination'}
        footer={
          <>
            <button className="btn btn-ghost" onClick={() => setDestModal(false)}>Cancel</button>
            <button className="btn btn-primary" onClick={saveDestination}>Save destination</button>
          </>
        }
      >
        <div className="field">
          <label>Title</label>
          <input className="input" value={destForm.title || ''} onChange={e => setDestForm({ ...destForm, title: e.target.value })} placeholder="e.g. TOKYO, JAPAN" />
        </div>
        <div className="field">
          <label>Price label</label>
          <input className="input" value={destForm.price || ''} onChange={e => setDestForm({ ...destForm, price: e.target.value })} placeholder="e.g. From $1,650" />
        </div>
        <div className="field" style={{ marginBottom: 0 }}>
          <label>Image</label>
          {destForm.image_url && (
            <img src={imageUrl(destForm.image_url)} alt="" style={{ width: '100%', height: 140, objectFit: 'cover', borderRadius: 'var(--radius-sm)', marginBottom: 10 }} />
          )}
          <label className="file-drop">
            <Upload size={15} style={{ verticalAlign: '-2px', marginRight: 6 }} />
            {destForm.image_url ? 'Replace image' : 'Upload image'}
            <input type="file" accept="image/*" onChange={e => upload(e, url => setDestForm(f => ({ ...f, image_url: url })))} />
          </label>
        </div>
      </Modal>

      <ConfirmDialog
        isOpen={deleteTarget !== null}
        title={`Delete ${deleteTarget?.kind}`}
        message={`Delete "${deleteTarget?.item?.title}"? This cannot be undone.`}
        confirmLabel="Delete"
        onConfirm={confirmDelete}
        onCancel={() => setDeleteTarget(null)}
      />
    </div>
  );
}
