import { useCallback, useEffect, useMemo, useState } from 'react';
import type { ChangeEvent } from 'react';
import { Plus, Edit2, Trash2, X, MapPin, Clock, Star, Search, Upload, CheckCircle2, XCircle, Hourglass } from 'lucide-react';
import { api, imageUrl, errorMessage } from '../api';
import type { Place, Category } from '../api';
import { Modal } from '../components/Modal';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { useToast } from '../components/toast-context';

interface PlaceForm {
  id?: number;
  place_name: string;
  latitude: string | number;
  longitude: string | number;
  description?: string | null;
  image_url?: string | null;
  category_ids: number[];
  // Read-only: computed from user ratings on the backend.
  rating?: number;
  num_ratings?: number;
}

const EMPTY_FORM: PlaceForm = {
  place_name: '',
  latitude: '',
  longitude: '',
  description: '',
  image_url: '',
  category_ids: [],
};

export function Locations() {
  const toast = useToast();

  const [places, setPlaces] = useState<Place[]>([]);
  const [categories, setCategories] = useState<Category[]>([]);
  const [loading, setLoading] = useState(true);
  const [query, setQuery] = useState('');

  const [placeModal, setPlaceModal] = useState(false);
  const [placeForm, setPlaceForm] = useState<PlaceForm>(EMPTY_FORM);
  const [saving, setSaving] = useState(false);

  const [catModal, setCatModal] = useState(false);
  const [catEditing, setCatEditing] = useState<Record<number, { minutes: number; points: number }>>({});

  const [deleteTarget, setDeleteTarget] = useState<Place | null>(null);

  // Rejection flow: reject requires a written reason (sent to the submitter).
  const [rejectTarget, setRejectTarget] = useState<Place | null>(null);
  const [rejectReason, setRejectReason] = useState('');
  const [rejecting, setRejecting] = useState(false);

  const fetchPlaces = useCallback(() => {
    api.getPlaces()
      .then(setPlaces)
      .catch(err => toast.error(errorMessage(err, 'Failed to load locations')))
      .finally(() => setLoading(false));
  }, [toast]);

  const fetchCategories = useCallback(() => {
    api.getCategories().then(setCategories).catch(() => {});
  }, []);

  useEffect(() => {
    fetchPlaces();
    fetchCategories();
  }, [fetchPlaces, fetchCategories]);

  const visible = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return places;
    return places.filter(p =>
      p.place_name.toLowerCase().includes(q) ||
      (p.description || '').toLowerCase().includes(q) ||
      (p.categories || []).some(c => c.name.toLowerCase().includes(q))
    );
  }, [places, query]);

  // User submissions awaiting review vs. everything else.
  const pendingPlaces = useMemo(
    () => visible.filter(p => p.status === 'pending'),
    [visible],
  );
  const listedPlaces = useMemo(
    () => visible.filter(p => p.status !== 'pending'),
    [visible],
  );

  const approvePlace = (place: Place) => {
    api.reviewPlace(place.id, 'approved')
      .then(() => {
        toast.success(`"${place.place_name}" approved — now public`);
        fetchPlaces();
      })
      .catch(err => toast.error(errorMessage(err, 'Review failed')));
  };

  const openReject = (place: Place) => {
    setRejectTarget(place);
    setRejectReason('');
  };

  const confirmReject = () => {
    if (!rejectTarget) return;
    const reason = rejectReason.trim();
    if (!reason) {
      toast.error('Please write a reason for rejection');
      return;
    }
    setRejecting(true);
    api.reviewPlace(rejectTarget.id, 'rejected', reason)
      .then(() => {
        toast.success(`"${rejectTarget.place_name}" rejected — submitter notified`);
        setRejectTarget(null);
        setRejectReason('');
        fetchPlaces();
      })
      .catch(err => toast.error(errorMessage(err, 'Review failed')))
      .finally(() => setRejecting(false));
  };

  const handleImage = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    try {
      const res = await api.uploadImage(file);
      setPlaceForm(f => ({ ...f, image_url: res.url }));
      toast.success('Image uploaded');
    } catch (err) {
      toast.error(errorMessage(err, 'Upload failed'));
    }
  };

  const openPlace = (place: Place | null = null) => {
    if (place) {
      setPlaceForm({
        id: place.id,
        place_name: place.place_name,
        latitude: place.latitude,
        longitude: place.longitude,
        description: place.description || '',
        image_url: place.image_url || '',
        category_ids: place.categories?.map(c => c.id) || [],
        rating: place.rating,
        num_ratings: place.num_ratings,
      });
    } else {
      setPlaceForm(EMPTY_FORM);
    }
    setPlaceModal(true);
  };

  const savePlace = () => {
    const payload = {
      place_name: placeForm.place_name,
      latitude: parseFloat(String(placeForm.latitude)),
      longitude: parseFloat(String(placeForm.longitude)),
      description: placeForm.description || '',
      image_url: placeForm.image_url || '',
      category_ids: placeForm.category_ids,
    };

    if (!payload.place_name?.trim() || isNaN(payload.latitude) || isNaN(payload.longitude)) {
      toast.error('Name, latitude and longitude are required');
      return;
    }
    if (payload.latitude < -90 || payload.latitude > 90 || payload.longitude < -180 || payload.longitude > 180) {
      toast.error('Coordinates are out of range');
      return;
    }

    setSaving(true);
    const req = placeForm.id ? api.updatePlace(placeForm.id, payload) : api.createPlace(payload);
    req.then(() => {
      toast.success(placeForm.id ? 'Location updated' : 'Location added');
      setPlaceModal(false);
      fetchPlaces();
    })
      .catch(err => toast.error(errorMessage(err, 'Error saving location')))
      .finally(() => setSaving(false));
  };

  const confirmDelete = () => {
    if (!deleteTarget) return;
    api.deletePlace(deleteTarget.id)
      .then(() => {
        toast.success(`Deleted ${deleteTarget.place_name}`);
        setDeleteTarget(null);
        fetchPlaces();
      })
      .catch(err => {
        toast.error(errorMessage(err));
        setDeleteTarget(null);
      });
  };

  const saveCategoryTimes = () => {
    const updates = Object.entries(catEditing).map(([id, v]) =>
      api.updateCategory(parseInt(id), { default_spending_minutes: v.minutes, points: v.points })
    );
    Promise.all(updates)
      .then(() => {
        toast.success('Category settings updated');
        setCatModal(false);
        fetchCategories();
      })
      .catch(err => toast.error(errorMessage(err, 'Error updating categories')));
  };

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Map Locations</h1>
          <p>Manage the places, coordinates, and categories shown on the explorer map.</p>
        </div>
        <div className="page-actions">
          <button
            className="btn btn-ghost"
            onClick={() => {
              const initial: Record<number, { minutes: number; points: number }> = {};
              categories.forEach(c => {
                initial[c.id] = { minutes: c.default_spending_minutes ?? 60, points: c.points ?? 10 };
              });
              setCatEditing(initial);
              setCatModal(true);
            }}
          >
            <Clock size={16} /> Category settings
          </button>
          <button className="btn btn-primary" onClick={() => openPlace()}>
            <Plus size={16} /> Add location
          </button>
        </div>
      </div>

      {/* User submissions awaiting review */}
      {pendingPlaces.length > 0 && (
        <div className="panel" style={{ marginBottom: 20, borderColor: 'var(--warning)' }}>
          <div className="panel-head">
            <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <Hourglass size={18} style={{ color: 'var(--warning)' }} />
              Pending review ({pendingPlaces.length})
            </h2>
            <span style={{ fontSize: '0.78rem', color: 'var(--muted)' }}>
              User submissions — approve to publish, reject to hide &amp; void points
            </span>
          </div>
          {pendingPlaces.map(item => (
            <div key={item.id} className="list-row">
              {item.image_url
                ? <img src={imageUrl(item.image_url)} className="thumb" alt={item.place_name} />
                : <div className="thumb-placeholder"><MapPin size={20} /></div>}
              <div className="grow">
                <div className="title" style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                  {item.place_name}
                  <span className="badge" style={{ background: 'var(--warning)', color: '#fff', fontSize: '0.68rem' }}>
                    pending
                  </span>
                </div>
                <div className="sub">
                  {item.latitude.toFixed(4)}, {item.longitude.toFixed(4)}
                  {item.created_by ? ` — submitted by ${item.created_by}` : ''}
                  {item.description ? ` — ${item.description.length > 60 ? item.description.slice(0, 60) + '…' : item.description}` : ''}
                </div>
                {(item.categories || []).length > 0 && (
                  <div style={{ display: 'flex', gap: 6, marginTop: 5, flexWrap: 'wrap' }}>
                    {item.categories.map(c => (
                      <span key={c.id} className="badge badge-accent" style={{ fontSize: '0.68rem' }}>{c.name}</span>
                    ))}
                  </div>
                )}
              </div>
              <button
                className="btn btn-primary"
                style={{ padding: '6px 12px', fontSize: '0.8rem' }}
                onClick={() => approvePlace(item)}
              >
                <CheckCircle2 size={14} /> Approve
              </button>
              <button
                className="btn btn-ghost"
                style={{ padding: '6px 12px', fontSize: '0.8rem', color: 'var(--danger)' }}
                onClick={() => openReject(item)}
              >
                <XCircle size={14} /> Reject
              </button>
              <button className="icon-btn" title="Edit before approving" onClick={() => openPlace(item)}>
                <Edit2 size={15} />
              </button>
            </div>
          ))}
        </div>
      )}

      <div className="panel">
        <div className="panel-head">
          <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            <MapPin size={18} style={{ color: 'var(--accent-hover)' }} />
            Locations ({listedPlaces.length})
          </h2>
          <div className="input-icon-wrap" style={{ width: 260, maxWidth: '50%' }}>
            <Search size={15} />
            <input className="input" placeholder="Search locations…" value={query} onChange={e => setQuery(e.target.value)} />
          </div>
        </div>

        {loading ? (
          <div className="spinner" />
        ) : listedPlaces.length === 0 ? (
          <div className="empty-state">
            <MapPin size={32} />
            <p>{places.length === 0 ? 'No locations yet. Add one to place it on the explorer map.' : 'No locations match your search.'}</p>
          </div>
        ) : (
          listedPlaces.map(item => (
            <div key={item.id} className="list-row">
              {item.image_url
                ? <img src={imageUrl(item.image_url)} className="thumb" alt={item.place_name} />
                : <div className="thumb-placeholder"><MapPin size={20} /></div>}
              <div className="grow">
                <div className="title" style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                  {item.place_name}
                  {item.status === 'rejected' && (
                    <span className="badge" style={{ background: 'var(--danger)', color: '#fff', fontSize: '0.68rem' }}>
                      rejected
                    </span>
                  )}
                  {item.num_ratings > 0 ? (
                    <span style={{ display: 'inline-flex', alignItems: 'center', gap: 3, color: 'var(--warning)', fontSize: '0.78rem', fontWeight: 600 }}>
                      <Star size={12} fill="currentColor" /> {item.rating.toFixed(1)}
                      <span style={{ color: 'var(--muted)', fontWeight: 500 }}>({item.num_ratings})</span>
                    </span>
                  ) : (
                    <span style={{ color: 'var(--muted)', fontSize: '0.72rem', fontWeight: 500 }}>No ratings yet</span>
                  )}
                </div>
                <div className="sub">
                  {item.latitude.toFixed(4)}, {item.longitude.toFixed(4)}
                  {item.description ? ` — ${item.description.length > 80 ? item.description.slice(0, 80) + '…' : item.description}` : ''}
                </div>
                {item.status === 'rejected' && item.rejection_reason && (
                  <div className="sub" style={{ marginTop: 4, color: 'var(--danger)' }}>
                    Reason: {item.rejection_reason}
                  </div>
                )}
                {(item.categories || []).length > 0 && (
                  <div style={{ display: 'flex', gap: 6, marginTop: 5, flexWrap: 'wrap' }}>
                    {item.categories.map(c => (
                      <span key={c.id} className="badge badge-accent" style={{ fontSize: '0.68rem' }}>{c.name}</span>
                    ))}
                  </div>
                )}
              </div>
              {item.status === 'rejected' && (
                <button className="icon-btn" title="Approve (restore)" onClick={() => approvePlace(item)}>
                  <CheckCircle2 size={15} />
                </button>
              )}
              <button className="icon-btn" onClick={() => openPlace(item)}><Edit2 size={15} /></button>
              <button className="icon-btn danger" onClick={() => setDeleteTarget(item)}><Trash2 size={15} /></button>
            </div>
          ))
        )}
      </div>

      {/* Place modal */}
      <Modal
        isOpen={placeModal}
        onClose={() => setPlaceModal(false)}
        title={placeForm.id ? 'Edit location' : 'Add location'}
        footer={
          <>
            <button className="btn btn-ghost" onClick={() => setPlaceModal(false)}>Cancel</button>
            <button className="btn btn-primary" onClick={savePlace} disabled={saving}>
              {saving ? 'Saving…' : 'Save location'}
            </button>
          </>
        }
      >
        <div className="field">
          <label>Location name</label>
          <input className="input" value={placeForm.place_name || ''} onChange={e => setPlaceForm({ ...placeForm, place_name: e.target.value })} placeholder="e.g. Edinburgh Castle" />
        </div>
        <div className="grid-2">
          <div className="field">
            <label>Latitude</label>
            <input type="number" step="0.0001" className="input" value={placeForm.latitude ?? ''} onChange={e => setPlaceForm({ ...placeForm, latitude: e.target.value })} placeholder="55.9486" />
          </div>
          <div className="field">
            <label>Longitude</label>
            <input type="number" step="0.0001" className="input" value={placeForm.longitude ?? ''} onChange={e => setPlaceForm({ ...placeForm, longitude: e.target.value })} placeholder="-3.1999" />
          </div>
        </div>
        {placeForm.id && (
          <div className="field">
            <label>Rating (from user reviews)</label>
            <div
              style={{
                display: 'flex',
                alignItems: 'center',
                gap: 8,
                padding: '10px 12px',
                background: 'var(--surface-3)',
                borderRadius: 'var(--radius-sm)',
                fontSize: '0.875rem',
                fontWeight: 600,
              }}
            >
              <Star size={15} fill="currentColor" style={{ color: 'var(--warning)' }} />
              {(placeForm.num_ratings ?? 0) > 0
                ? `${(placeForm.rating ?? 0).toFixed(1)} average from ${placeForm.num_ratings} rating${placeForm.num_ratings === 1 ? '' : 's'}`
                : 'No ratings yet'}
              <span style={{ color: 'var(--muted)', fontWeight: 400, fontSize: '0.78rem', marginLeft: 'auto' }}>
                Computed from app users — not editable
              </span>
            </div>
          </div>
        )}
        <div className="field">
          <label>Categories</label>
          <select
            className="input"
            value=""
            onChange={e => {
              const id = parseInt(e.target.value);
              if (id && !(placeForm.category_ids || []).includes(id)) {
                setPlaceForm({ ...placeForm, category_ids: [...(placeForm.category_ids || []), id] });
              }
            }}
          >
            <option value="" disabled>Select a category to add…</option>
            {categories.map(cat => (
              <option key={cat.id} value={cat.id} disabled={(placeForm.category_ids || []).includes(cat.id)}>
                {cat.name}
              </option>
            ))}
          </select>
          {(placeForm.category_ids || []).length > 0 && (
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8, marginTop: 10 }}>
              {(placeForm.category_ids || []).map(id => {
                const cat = categories.find(c => c.id === id);
                if (!cat) return null;
                return (
                  <span key={id} className="chip">
                    {cat.name}
                    <button onClick={() => setPlaceForm({ ...placeForm, category_ids: placeForm.category_ids.filter((cid: number) => cid !== id) })}>
                      <X size={13} />
                    </button>
                  </span>
                );
              })}
            </div>
          )}
        </div>
        <div className="field">
          <label>Description</label>
          <textarea className="input" rows={3} value={placeForm.description || ''} onChange={e => setPlaceForm({ ...placeForm, description: e.target.value })} placeholder="Describe the significance or history of this place…" />
        </div>
        <div className="field" style={{ marginBottom: 0 }}>
          <label>Image</label>
          {placeForm.image_url && (
            <img src={imageUrl(placeForm.image_url)} alt="" style={{ width: '100%', height: 150, objectFit: 'cover', borderRadius: 'var(--radius-sm)', marginBottom: 10 }} />
          )}
          <label className="file-drop">
            <Upload size={15} style={{ verticalAlign: '-2px', marginRight: 6 }} />
            {placeForm.image_url ? 'Replace image' : 'Upload image'}
            <input type="file" accept="image/*" onChange={handleImage} />
          </label>
        </div>
      </Modal>

      {/* Category settings modal: visit duration + completion XP */}
      <Modal
        isOpen={catModal}
        onClose={() => setCatModal(false)}
        title="Category settings"
        footer={
          <>
            <button className="btn btn-ghost" onClick={() => setCatModal(false)}>Cancel</button>
            <button className="btn btn-primary" onClick={saveCategoryTimes}>Save settings</button>
          </>
        }
      >
        <p style={{ fontSize: '0.85rem', marginBottom: 16 }}>
          Per category: the default visit time (used by the itinerary builder) and the XP
          awarded when a traveler completes a location of that category.
        </p>
        <div style={{ maxHeight: 340, overflowY: 'auto', display: 'flex', flexDirection: 'column', gap: 8 }}>
          {categories.map(cat => (
            <div
              key={cat.id}
              style={{
                display: 'flex',
                justifyContent: 'space-between',
                alignItems: 'center',
                padding: '8px 12px',
                background: 'var(--surface-3)',
                borderRadius: 'var(--radius-sm)',
              }}
            >
              <span style={{ fontWeight: 600, fontSize: '0.875rem' }}>{cat.name}</span>
              <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <input
                  type="number"
                  min="0"
                  step="5"
                  className="input"
                  style={{ width: 74, textAlign: 'center', padding: '6px 8px' }}
                  value={catEditing[cat.id]?.minutes ?? cat.default_spending_minutes ?? 60}
                  onChange={e => setCatEditing({
                    ...catEditing,
                    [cat.id]: {
                      minutes: parseInt(e.target.value) || 0,
                      points: catEditing[cat.id]?.points ?? cat.points ?? 10,
                    },
                  })}
                />
                <span style={{ fontSize: '0.78rem', color: 'var(--muted)' }}>min</span>
                <input
                  type="number"
                  min="0"
                  step="5"
                  className="input"
                  style={{ width: 74, textAlign: 'center', padding: '6px 8px' }}
                  value={catEditing[cat.id]?.points ?? cat.points ?? 10}
                  onChange={e => setCatEditing({
                    ...catEditing,
                    [cat.id]: {
                      minutes: catEditing[cat.id]?.minutes ?? cat.default_spending_minutes ?? 60,
                      points: parseInt(e.target.value) || 0,
                    },
                  })}
                />
                <span style={{ fontSize: '0.78rem', color: 'var(--warning)', fontWeight: 600 }}>XP</span>
              </div>
            </div>
          ))}
        </div>
      </Modal>

      {/* Reject reason modal */}
      <Modal
        isOpen={rejectTarget !== null}
        onClose={() => setRejectTarget(null)}
        title="Reject submission"
        footer={
          <>
            <button className="btn btn-ghost" onClick={() => setRejectTarget(null)}>Cancel</button>
            <button
              className="btn btn-primary"
              style={{ background: 'var(--danger)', borderColor: 'var(--danger)' }}
              onClick={confirmReject}
              disabled={rejecting || !rejectReason.trim()}
            >
              <XCircle size={15} /> Reject &amp; notify
            </button>
          </>
        }
      >
        <p style={{ marginTop: 0, color: 'var(--muted)', fontSize: '0.85rem' }}>
          Rejecting <strong>{rejectTarget?.place_name}</strong>
          {rejectTarget?.created_by ? <> (submitted by {rejectTarget.created_by})</> : null} hides
          it from the map and voids its completion points. The reason below is sent to the submitter
          inside the app.
        </p>
        <div className="form-group">
          <label>Reason for rejection</label>
          <textarea
            className="input"
            rows={4}
            autoFocus
            value={rejectReason}
            onChange={e => setRejectReason(e.target.value)}
            placeholder="e.g. This location already exists, or the details couldn't be verified."
          />
        </div>
      </Modal>

      <ConfirmDialog
        isOpen={deleteTarget !== null}
        title="Delete location"
        message={`Delete "${deleteTarget?.place_name}" from the explorer map? This cannot be undone.`}
        confirmLabel="Delete location"
        onConfirm={confirmDelete}
        onCancel={() => setDeleteTarget(null)}
      />
    </div>
  );
}
