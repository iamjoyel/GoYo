import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { ChangeEvent, CSSProperties } from 'react';
import { Plus, Edit2, Trash2, X, MapPin, Clock, Star, Search, Upload, CheckCircle2, XCircle, Hourglass } from 'lucide-react';
import { api, imageUrl, errorMessage } from '../api';
import type { Place, Category, PlaceHourEntry } from '../api';
import { Modal } from '../components/Modal';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { useToast } from '../components/toast-context';
import { LoadError } from '../components/LoadError';
import { Pagination } from '../components/Pagination';
import { clampPage } from '../lib/pager';
import { Thumb } from '../components/Thumb';
import { TrailheadsPanel } from '../components/TrailheadsPanel';
import { TravellerPhotosPanel } from '../components/TravellerPhotosPanel';

interface PlaceForm {
  id?: number;
  place_name: string;
  latitude: string | number;
  longitude: string | number;
  description?: string | null;
  image_url?: string | null;
  is_paid: boolean;
  opening_time: string;
  closing_time: string;
  is_24_hours: boolean;
  // Optional admin seed rating baseline (blended with real ratings).
  seed_rating: string | number;
  seed_count: string | number;
  category_ids: number[];
  trailheads_enabled: boolean;
  // Read-only: computed (seed blended with user ratings) on the backend.
  rating?: number;
  num_ratings?: number;
}

const WEEKDAY_LABELS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

// The two check-in rings, for the category manager's wording only. The ring
// that actually applies is the backend's (completion_radius_m), chosen from
// `categories.large_area`; these numbers are here so the admin reads what the
// checkbox does rather than "wide area" with no units. Keep them in step with
// BASE_COMPLETION_RADIUS_M / LARGE_COMPLETION_RADIUS_M in backend/main.py.
const BASE_RADIUS_M = 150;
const LARGE_AREA_RADIUS_M = 200;

// A checkbox on its own line, under a .cat-row. Matches the inline-labelled
// checkboxes this page already uses (trailheads, "Closed").
const WIDE_AREA_TOGGLE: CSSProperties = {
  display: 'flex', alignItems: 'center', gap: 7, marginTop: 8,
  fontSize: '0.75rem', color: 'var(--muted)', cursor: 'pointer',
};

/**
 * How a stored coordinate is written out.
 *
 * At least four decimals, so a place saved before we kept seven still reads
 * as a coordinate rather than "55.94"; at most seven, because that is what is
 * stored now (~1.1 cm). Deliberately not a fixed seven: padding an older
 * 4 dp row to 55.9444000 would claim a precision it does not have.
 * `useGrouping` off -- a longitude is not a quantity.
 */
const COORD_FORMAT = new Intl.NumberFormat('en-US', {
  minimumFractionDigits: 4,
  maximumFractionDigits: 7,
  useGrouping: false,
});
const formatCoord = (value: number) => COORD_FORMAT.format(value);

// Empty full-week shape the editor starts from — matches the always-7-entries
// contract of GET/PUT .../hours (weekday 0=Monday ... 6=Sunday).
const emptyWeekHours = (): PlaceHourEntry[] =>
  Array.from({ length: 7 }, (_, weekday) => ({ weekday, opens: '', closes: '', closed: false }));

const EMPTY_FORM: PlaceForm = {
  place_name: '',
  latitude: '',
  longitude: '',
  description: '',
  image_url: '',
  is_paid: false,
  opening_time: '',
  closing_time: '',
  is_24_hours: false,
  seed_rating: '',
  seed_count: '',
  category_ids: [],
  trailheads_enabled: false,
};

const PAGE_SIZE = 25;

export function Locations() {
  const toast = useToast();

  const [places, setPlaces] = useState<Place[]>([]);
  const [categories, setCategories] = useState<Category[]>([]);
  const [loading, setLoading] = useState(true);
  const [query, setQuery] = useState('');
  // '' is every category and 'none' is the places that have none at all.
  // Held as a string because that is what a <select> hands back; the ids
  // themselves are numbers.
  const [categoryFilter, setCategoryFilter] = useState('');
  const [page, setPage] = useState(1);

  const [placeModal, setPlaceModal] = useState(false);
  const [placeForm, setPlaceForm] = useState<PlaceForm>(EMPTY_FORM);
  const [saving, setSaving] = useState(false);

  // Weekly (per-weekday) opening hours — separate table/endpoint from the
  // single opening_time/closing_time/is_24_hours window on the place itself.
  const [weekHours, setWeekHours] = useState<PlaceHourEntry[]>(emptyWeekHours());
  const [lastAdmissionMinutes, setLastAdmissionMinutes] = useState('');
  const [hoursLoading, setHoursLoading] = useState(false);
  const [hoursSaving, setHoursSaving] = useState(false);
  /**
   * Why the week on screen cannot be trusted, when it cannot.
   *
   * A failed load used to leave `emptyWeekHours()` sitting in an enabled
   * editor, and saving that sends seven days of `opens: null, closes: null,
   * closed: false` -- "open, hours unknown" every day -- straight over a real
   * schedule. The toast had long since faded.
   */
  const [hoursError, setHoursError] = useState('');
  /**
   * Which hours request the editor is currently showing.
   *
   * Open place A, open place B before A answers, and A's response landed in
   * B's editor with no check at all -- and the next save wrote A's schedule
   * onto B. Bumped on every open, so only the newest request may write.
   */
  const hoursSeq = useRef(0);

  const [catModal, setCatModal] = useState(false);
  const [catEditing, setCatEditing] = useState<Record<number, { name: string; minutes: number; points: number; largeArea: boolean }>>({});
  const [newCat, setNewCat] = useState({ name: '', icon_name: '', minutes: 60, points: 10, largeArea: false });
  const [catBusy, setCatBusy] = useState(false);
  const [catConfirmDel, setCatConfirmDel] = useState<number | null>(null);

  const [deleteTarget, setDeleteTarget] = useState<Place | null>(null);
  const [loadError, setLoadError] = useState('');

  // Rejection flow: reject requires a written reason (sent to the submitter).
  const [rejectTarget, setRejectTarget] = useState<Place | null>(null);
  const [rejectReason, setRejectReason] = useState('');
  const [rejecting, setRejecting] = useState(false);

  // Whether `places` holds the server's whole list, and which load may write
  // it: a load that left before a spot was added answers without that spot.
  const placesLoaded = useRef(false);
  const placesSeq = useRef(0);
  const fetchPlaces = useCallback(() => {
    const seq = ++placesSeq.current;
    api.getPlaces()
      .then(list => {
        if (seq !== placesSeq.current) return;
        placesLoaded.current = true;
        setPlaces(list);
        setLoadError('');
      })
      .catch(err => {
        if (seq !== placesSeq.current) return;
        // Held in state, not only toasted. Once the toast faded this page
        // said "No locations yet. Add one..." while the backend was simply
        // unreachable -- an invitation to re-add places that already exist.
        setLoadError(errorMessage(err, 'Failed to load locations'));
        toast.error(errorMessage(err, 'Failed to load locations'));
      })
      .finally(() => { if (seq === placesSeq.current) setLoading(false); });
  }, [toast]);

  // Remembered rather than swallowed. The category manager's empty state
  // reads "No categories yet — add one above.", so a failed load invited
  // someone to re-create categories that already exist: the same trap the
  // LoadError component was written for on this page's place list, one modal
  // further in. Found by grepping B1's siblings, not by the audit.
  const [catError, setCatError] = useState('');
  const fetchCategories = useCallback(() => {
    api.getCategories().then(
      list => { setCategories(list); setCatError(''); },
      (err: unknown) => setCatError(errorMessage(err, 'Could not load the categories')),
    );
  }, []);

  useEffect(() => {
    fetchPlaces();
    fetchCategories();
  }, [fetchPlaces, fetchCategories]);

  const searched = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return places;
    return places.filter(p =>
      p.place_name.toLowerCase().includes(q) ||
      (p.description || '').toLowerCase().includes(q) ||
      (p.categories || []).some(c => c.name.toLowerCase().includes(q))
    );
  }, [places, query]);

  /**
   * How many of the searched places each category holds, and how many hold
   * none.
   *
   * Counted after the text search and before the category filter, so the
   * number beside an option is exactly how many rows picking it will show.
   * "Beaches (12)" that then lists three would be worse than no number.
   * A place in two categories counts once under each: the question is what
   * is in a category, not how the places divide up.
   */
  const categoryCounts = useMemo(() => {
    const counts = new Map<number | 'none', number>();
    for (const p of searched) {
      const own = p.categories || [];
      if (own.length === 0) {
        counts.set('none', (counts.get('none') ?? 0) + 1);
        continue;
      }
      for (const c of own) counts.set(c.id, (counts.get(c.id) ?? 0) + 1);
    }
    return counts;
  }, [searched]);

  /**
   * The filter actually in force.
   *
   * The category manager on this very page can delete a category. Derived
   * rather than stored so a filter naming one that has gone simply stops
   * applying: holding the dead id would empty the list while the picker,
   * having no matching option, read as though nothing were filtered.
   */
  const activeCategory =
    categoryFilter === 'none' || categories.some(c => String(c.id) === categoryFilter)
      ? categoryFilter
      : '';

  const visible = useMemo(() => {
    if (!activeCategory) return searched;
    if (activeCategory === 'none') {
      return searched.filter(p => (p.categories || []).length === 0);
    }
    const id = Number(activeCategory);
    return searched.filter(p => (p.categories || []).some(c => c.id === id));
  }, [searched, activeCategory]);

  const savedPlace = placeForm.id ? places.find(p => p.id === placeForm.id) : undefined;

  // User submissions awaiting review vs. everything else.
  const pendingPlaces = useMemo(
    () => visible.filter(p => p.status === 'pending'),
    [visible],
  );
  const listedPlaces = useMemo(
    () => visible.filter(p => p.status !== 'pending'),
    [visible],
  );

  const safePage = clampPage(page, listedPlaces.length, PAGE_SIZE);
  const pageRows = listedPlaces.slice((safePage - 1) * PAGE_SIZE, safePage * PAGE_SIZE);

  /**
   * Applies a change to the list on screen instead of loading every spot
   * again: the whole list is about 6 MB, and reloading it after each save
   * used up the database's monthly traffic allowance in one bulk edit. Until
   * the list has loaded there is nothing to apply it to, so that loads it.
   */
  const changePlaces = (change: (list: Place[]) => Place[]) => {
    if (placesLoaded.current) setPlaces(change);
    else fetchPlaces();
  };

  /** Replaces the spot the server just answered with, or adds a new one. */
  const putPlace = (saved: Place) => changePlaces(list =>
    list.some(p => p.id === saved.id)
      ? list.map(p => (p.id === saved.id ? saved : p))
      : [...list, saved]);

  const approvePlace = (place: Place) => {
    api.reviewPlace(place.id, 'approved')
      .then(saved => {
        toast.success(`"${place.place_name}" approved — now public`);
        putPlace(saved);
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
      .then(saved => {
        toast.success(`"${rejectTarget.place_name}" rejected — submitter notified`);
        setRejectTarget(null);
        setRejectReason('');
        putPlace(saved);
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

  const loadHours = (placeId: number) => {
    const seq = ++hoursSeq.current;
    setHoursError('');
    setHoursLoading(true);
    api.getPlaceHours(placeId)
      .then(res => {
        if (seq !== hoursSeq.current) return;
        setWeekHours(res.hours.map(h => ({ ...h, opens: h.opens || '', closes: h.closes || '' })));
        setLastAdmissionMinutes(res.last_admission_minutes != null ? String(res.last_admission_minutes) : '');
      })
      .catch(err => {
        if (seq !== hoursSeq.current) return;
        // Remembered rather than toasted: the editor is open in front of the
        // admin, and a toast that fades leaves a blank week looking like this
        // place's real hours.
        setHoursError(errorMessage(err, 'Failed to load weekly hours'));
      })
      .finally(() => { if (seq === hoursSeq.current) setHoursLoading(false); });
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
        is_paid: place.is_paid ?? false,
        opening_time: place.opening_time || '',
        closing_time: place.closing_time || '',
        is_24_hours: place.is_24_hours ?? false,
        seed_rating: place.seed_rating ? place.seed_rating : '',
        seed_count: place.seed_count ? place.seed_count : '',
        category_ids: place.categories?.map(c => c.id) || [],
        trailheads_enabled: place.trailheads_enabled ?? false,
        rating: place.rating,
        num_ratings: place.num_ratings,
      });
      setWeekHours(emptyWeekHours());
      setLastAdmissionMinutes('');
      loadHours(place.id);
    } else {
      // Bumped here too: a load still in flight for the place that was open a
      // moment ago must not drop its hours into a brand new one's form.
      hoursSeq.current += 1;
      setHoursError('');
      setHoursLoading(false);
      setPlaceForm(EMPTY_FORM);
      setWeekHours(emptyWeekHours());
      setLastAdmissionMinutes('');
    }
    setPlaceModal(true);
  };

  const updateWeekHour = (weekday: number, patch: Partial<PlaceHourEntry>) => {
    setWeekHours(hours => hours.map(h => (h.weekday === weekday ? { ...h, ...patch } : h)));
  };

  const saveWeekHours = () => {
    const id = placeForm.id;
    // Never write the blank default week over a schedule we failed to read,
    // and never write one we have not finished reading.
    if (!id || hoursError || hoursLoading) return;
    const seq = hoursSeq.current;
    setHoursSaving(true);
    api.savePlaceHours(id, {
      last_admission_minutes: lastAdmissionMinutes.trim() ? parseInt(lastAdmissionMinutes, 10) : null,
      hours: weekHours.map(h => ({
        weekday: h.weekday,
        // A closed day ignores whatever times it's holding. Otherwise send
        // opens/closes as-is: closes <= opens is a legitimate overnight
        // window (e.g. a bar open 22:00-02:00) — the backend deliberately
        // allows that, so never validate or swap them here.
        opens: h.closed ? null : (h.opens || null),
        closes: h.closed ? null : (h.closes || null),
        closed: h.closed,
      })),
    })
      .then(res => {
        // The save itself stands -- it went to `id`. Only the editor needs
        // the identity check, because by now it may be showing another place.
        if (seq === hoursSeq.current) {
          setWeekHours(res.hours.map(h => ({ ...h, opens: h.opens || '', closes: h.closes || '' })));
          setLastAdmissionMinutes(res.last_admission_minutes != null ? String(res.last_admission_minutes) : '');
        }
        toast.success('Weekly hours saved');
      })
      .catch(err => toast.error(errorMessage(err, 'Could not save weekly hours')))
      // Always cleared: this is a busy flag, and leaving it set would strand
      // the Save button of whichever place is open now.
      .finally(() => setHoursSaving(false));
  };

  const savePlace = () => {
    const payload = {
      place_name: placeForm.place_name,
      latitude: parseFloat(String(placeForm.latitude)),
      longitude: parseFloat(String(placeForm.longitude)),
      description: placeForm.description || '',
      image_url: placeForm.image_url || '',
      is_paid: placeForm.is_paid,
      is_24_hours: placeForm.is_24_hours,
      opening_time: placeForm.is_24_hours ? null : (placeForm.opening_time || null),
      closing_time: placeForm.is_24_hours ? null : (placeForm.closing_time || null),
      seed_rating: String(placeForm.seed_rating).trim() ? parseFloat(String(placeForm.seed_rating)) : null,
      seed_count: String(placeForm.seed_count).trim() ? parseInt(String(placeForm.seed_count)) : null,
      category_ids: placeForm.category_ids,
      trailheads_enabled: placeForm.trailheads_enabled,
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
    req.then(saved => {
      toast.success(placeForm.id ? 'Location updated' : 'Location added');
      setPlaceModal(false);
      putPlace(saved);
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
        changePlaces(list => list.filter(p => p.id !== deleteTarget.id));
      })
      .catch(err => {
        toast.error(errorMessage(err));
        setDeleteTarget(null);
      });
  };

  const openCategoryManager = () => {
    const initial: Record<number, { name: string; minutes: number; points: number; largeArea: boolean }> = {};
    categories.forEach(c => {
      initial[c.id] = { name: c.name, minutes: c.default_spending_minutes ?? 60, points: c.points ?? 10,
                        largeArea: !!c.large_area };
    });
    setCatEditing(initial);
    setNewCat({ name: '', icon_name: '', minutes: 60, points: 10, largeArea: false });
    setCatConfirmDel(null);
    setCatModal(true);
  };

  const addCategory = () => {
    const name = newCat.name.trim();
    if (!name) { toast.error('Enter a category name'); return; }
    setCatBusy(true);
    api.createCategory({
      name,
      icon_name: newCat.icon_name.trim() || undefined,
      default_spending_minutes: newCat.minutes,
      points: newCat.points,
      large_area: newCat.largeArea,
    })
      .then(() => {
        toast.success(`Category "${name}" added`);
        setNewCat({ name: '', icon_name: '', minutes: 60, points: 10, largeArea: false });
        fetchCategories();
      })
      .catch(err => toast.error(errorMessage(err, 'Could not add category')))
      .finally(() => setCatBusy(false));
  };

  const saveCategory = (id: number) => {
    const v = catEditing[id];
    if (!v || !v.name.trim()) { toast.error('Category name is required'); return; }
    setCatBusy(true);
    api.updateCategory(id, { name: v.name.trim(), default_spending_minutes: v.minutes, points: v.points,
                             large_area: v.largeArea })
      .then(saved => {
        toast.success('Category saved');
        fetchCategories();
        // Each spot carries its own copy of its categories.
        changePlaces(list => list.map(p => (p.categories?.some(c => c.id === id)
          ? { ...p, categories: p.categories.map(c => (c.id === id ? saved : c)) } : p)));
      })
      .catch(err => toast.error(errorMessage(err, 'Could not save category')))
      .finally(() => setCatBusy(false));
  };

  const removeCategory = (id: number) => {
    setCatBusy(true);
    api.deleteCategory(id)
      .then(res => {
        toast.success(res.unlinked_places > 0
          ? `Category deleted (removed from ${res.unlinked_places} place${res.unlinked_places === 1 ? '' : 's'})`
          : 'Category deleted');
        setCatConfirmDel(null);
        fetchCategories();
        changePlaces(list => list.map(p => (p.categories?.some(c => c.id === id)
          ? { ...p, categories: p.categories.filter(c => c.id !== id) } : p)));
      })
      .catch(err => toast.error(errorMessage(err, 'Could not delete category')))
      .finally(() => setCatBusy(false));
  };

  return (
    <div>
      <div className="page-header">
        <div>
          <h1>Map Locations</h1>
          <p>Manage the places, coordinates, and categories shown on the explorer map.</p>
        </div>
        <div className="page-actions">
          <button className="btn btn-ghost" onClick={openCategoryManager}>
            <Clock size={16} /> Manage categories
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
          <div className="panel-scroll-sm">
          {pendingPlaces.map(item => (
            <div key={item.id} className="list-row">
              {item.image_url
                ? <Thumb path={item.image_url} alt={item.place_name} />
                : <div className="thumb-placeholder"><MapPin size={20} /></div>}
              <div className="grow">
                <div className="title" style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                  {item.place_name}
                  <span className="badge" style={{ background: 'var(--warning)', color: '#fff', fontSize: '0.68rem' }}>
                    pending
                  </span>
                </div>
                <div className="sub">
                  {formatCoord(item.latitude)}, {formatCoord(item.longitude)}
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
        </div>
      )}

      <div className="panel">
        <div className="panel-head">
          <h2 style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            <MapPin size={18} style={{ color: 'var(--accent-hover)' }} />
            Locations ({listedPlaces.length})
          </h2>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
            {/* Both controls send you back to page 1: staying on page 3 of a
                narrower match is an empty table over a real total. */}
            <select
              className="input"
              style={{ width: 200 }}
              aria-label="Filter by category"
              value={activeCategory}
              onChange={e => { setCategoryFilter(e.target.value); setPage(1); }}
            >
              {/* Says so when the category list itself failed, rather than
                  offering an empty dropdown that reads as "there are no
                  categories". */}
              <option value="">{catError ? 'All categories (list unavailable)' : 'All categories'}</option>
              {/* Worth its own entry: a spot with no category is the one an
                  admin most needs to find, and nothing else surfaces them. */}
              <option value="none">No category ({categoryCounts.get('none') ?? 0})</option>
              {categories.map(c => (
                <option key={c.id} value={String(c.id)}>
                  {c.name} ({categoryCounts.get(c.id) ?? 0})
                </option>
              ))}
            </select>
            <div className="input-icon-wrap" style={{ width: 260, maxWidth: '50%' }}>
              <Search size={15} />
              <input className="input" placeholder="Search locations…" value={query} onChange={e => { setQuery(e.target.value); setPage(1); }} />
            </div>
          </div>
        </div>

        {loading ? (
          <div className="spinner" />
        ) : loadError ? (
          <LoadError message={loadError} onRetry={() => { setLoading(true); fetchPlaces(); }} />
        ) : listedPlaces.length === 0 ? (
          <div className="empty-state">
            <MapPin size={32} />
            <p>{places.length === 0
              ? 'No locations yet. Add one to place it on the explorer map.'
              : activeCategory && !query.trim()
                ? 'No locations in this category.'
                : 'No locations match your search.'}</p>
          </div>
        ) : (
          // Keyed, so each page starts from its top.
          <div className="panel-scroll" key={safePage}>
          {pageRows.map(item => (
            <div key={item.id} className="list-row">
              {item.image_url
                ? <Thumb path={item.image_url} alt={item.place_name} />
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
                  {formatCoord(item.latitude)}, {formatCoord(item.longitude)}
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
          ))}
          </div>
        )}
        {!loading && !loadError && (
          <Pagination page={safePage} pageSize={PAGE_SIZE} total={listedPlaces.length} noun="location" onPage={setPage} />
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
            {/* Seven decimals, ~1.1 cm, matching what the backend stores. The
                step is advisory -- there is no form submit to block on it --
                but at 0.0001 it marked every precise coordinate :invalid and
                made the spinner snap a pin back onto an 11 m grid. */}
            <input type="number" step="0.0000001" className="input" value={placeForm.latitude ?? ''} onChange={e => setPlaceForm({ ...placeForm, latitude: e.target.value })} placeholder="55.9444321" />
          </div>
          <div className="field">
            <label>Longitude</label>
            <input type="number" step="0.0000001" className="input" value={placeForm.longitude ?? ''} onChange={e => setPlaceForm({ ...placeForm, longitude: e.target.value })} placeholder="-3.1883749" />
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
          <label>Starting rating (optional)</label>
          <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
            <input type="number" min="0" max="5" step="0.1" className="input" style={{ width: 90 }}
              value={placeForm.seed_rating} placeholder="4.5"
              onChange={e => setPlaceForm({ ...placeForm, seed_rating: e.target.value })} />
            <span style={{ color: 'var(--muted)', fontSize: '0.82rem' }}>avg from</span>
            <input type="number" min="0" step="1" className="input" style={{ width: 90 }}
              value={placeForm.seed_count} placeholder="122"
              onChange={e => setPlaceForm({ ...placeForm, seed_count: e.target.value })} />
            <span style={{ color: 'var(--muted)', fontSize: '0.82rem' }}>people</span>
          </div>
          <span style={{ fontSize: '0.75rem', color: 'var(--muted)', marginTop: 4, display: 'block' }}>
            A baseline average shown until real users rate. Leave blank for none — real
            ratings then blend in and are the only thing that moves the average from here.
          </span>
        </div>
        <div className="field">
          <label>Entry cost</label>
          <div style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
            <button
              type="button"
              role="switch"
              aria-checked={placeForm.is_paid}
              aria-label="Toggle paid entry"
              onClick={() => setPlaceForm({ ...placeForm, is_paid: !placeForm.is_paid })}
              style={{
                position: 'relative',
                width: 46,
                height: 26,
                flex: '0 0 auto',
                padding: 0,
                borderRadius: 999,
                cursor: 'pointer',
                border: '1px solid ' + (placeForm.is_paid ? 'var(--warning)' : 'var(--border-strong)'),
                background: placeForm.is_paid ? 'var(--warning)' : 'var(--surface-3)',
                transition: 'background 0.15s ease, border-color 0.15s ease',
              }}
            >
              <span
                style={{
                  position: 'absolute',
                  top: 2,
                  left: placeForm.is_paid ? 22 : 2,
                  width: 20,
                  height: 20,
                  borderRadius: '50%',
                  background: '#fff',
                  transition: 'left 0.15s ease',
                }}
              />
            </button>
            <span style={{ fontWeight: 600, color: placeForm.is_paid ? 'var(--warning)' : 'var(--muted)' }}>
              {placeForm.is_paid ? 'Paid' : 'Free'}
            </span>
          </div>
          <span style={{ fontSize: '0.75rem', color: 'var(--muted)', marginTop: 4, display: 'block' }}>
            Shown as a badge on the spot's popup in the app.
          </span>
        </div>
        <div className="field">
          <label>Opening hours <span style={{ color: 'var(--muted)', fontWeight: 400 }}>(optional)</span></label>
          <div style={{ display: 'flex', alignItems: 'center', gap: 12, marginBottom: placeForm.is_24_hours ? 0 : 10 }}>
            <button
              type="button"
              role="switch"
              aria-checked={placeForm.is_24_hours}
              aria-label="Toggle open 24 hours"
              onClick={() => setPlaceForm({ ...placeForm, is_24_hours: !placeForm.is_24_hours })}
              style={{
                position: 'relative',
                width: 46,
                height: 26,
                flex: '0 0 auto',
                padding: 0,
                borderRadius: 999,
                cursor: 'pointer',
                border: '1px solid ' + (placeForm.is_24_hours ? 'var(--accent)' : 'var(--border-strong)'),
                background: placeForm.is_24_hours ? 'var(--accent)' : 'var(--surface-3)',
                transition: 'background 0.15s ease, border-color 0.15s ease',
              }}
            >
              <span
                style={{
                  position: 'absolute',
                  top: 2,
                  left: placeForm.is_24_hours ? 22 : 2,
                  width: 20,
                  height: 20,
                  borderRadius: '50%',
                  background: '#fff',
                  transition: 'left 0.15s ease',
                }}
              />
            </button>
            <span style={{ fontWeight: 600, color: placeForm.is_24_hours ? 'var(--accent-hover)' : 'var(--muted)' }}>
              Open 24 hours
            </span>
          </div>
          {!placeForm.is_24_hours && (
            <div style={{ display: 'flex', gap: 10 }}>
              <div style={{ flex: 1 }}>
                <span style={{ fontSize: '0.72rem', color: 'var(--muted)', display: 'block', marginBottom: 4 }}>Opens</span>
                <input
                  type="time"
                  className="input"
                  value={placeForm.opening_time}
                  onChange={e => setPlaceForm({ ...placeForm, opening_time: e.target.value })}
                />
              </div>
              <div style={{ flex: 1 }}>
                <span style={{ fontSize: '0.72rem', color: 'var(--muted)', display: 'block', marginBottom: 4 }}>Closes</span>
                <input
                  type="time"
                  className="input"
                  value={placeForm.closing_time}
                  onChange={e => setPlaceForm({ ...placeForm, closing_time: e.target.value })}
                />
              </div>
            </div>
          )}
          <span style={{ fontSize: '0.75rem', color: 'var(--muted)', marginTop: 4, display: 'block' }}>
            Shown on the spot's popup in the app. Leave blank to hide.
          </span>
        </div>
        <div className="field">
          <label>Weekly hours <span style={{ color: 'var(--muted)', fontWeight: 400 }}>(optional)</span></label>
          {!placeForm.id ? (
            <div style={{ fontSize: '0.8rem', color: 'var(--muted)', padding: '10px 12px', background: 'var(--surface-3)', borderRadius: 'var(--radius-sm)' }}>
              Save this location first, then come back to set per-day hours.
            </div>
          ) : (
            <>
              <span style={{ fontSize: '0.75rem', color: 'var(--muted)', marginBottom: 10, display: 'block' }}>
                Per-day hours take precedence over the single opening window above, which stays as
                the fallback for any day left blank here.
              </span>
              {hoursLoading ? (
                <div className="spinner" />
              ) : hoursError ? (
                /* The editor and its Save button go together: with the real
                   schedule unknown, there must be nothing here that can
                   overwrite it. */
                <LoadError
                  message={hoursError}
                  onRetry={() => { if (placeForm.id) loadHours(placeForm.id); }}
                />
              ) : (
                <>
                  {weekHours.map(entry => (
                    <div key={entry.weekday} style={{ display: 'flex', gap: 8, alignItems: 'center', marginBottom: 6 }}>
                      <span style={{ width: 32, fontSize: '0.78rem', fontWeight: 600, color: 'var(--muted)' }}>
                        {WEEKDAY_LABELS[entry.weekday]}
                      </span>
                      <input
                        type="time"
                        className="input"
                        style={{ flex: 1 }}
                        disabled={entry.closed}
                        value={entry.opens || ''}
                        onChange={e => updateWeekHour(entry.weekday, { opens: e.target.value })}
                      />
                      <input
                        type="time"
                        className="input"
                        style={{ flex: 1 }}
                        disabled={entry.closed}
                        value={entry.closes || ''}
                        onChange={e => updateWeekHour(entry.weekday, { closes: e.target.value })}
                      />
                      <label style={{ display: 'flex', alignItems: 'center', gap: 5, fontSize: '0.75rem', color: 'var(--muted)', whiteSpace: 'nowrap' }}>
                        <input
                          type="checkbox"
                          checked={entry.closed}
                          onChange={e => updateWeekHour(entry.weekday, { closed: e.target.checked })}
                        />
                        Closed
                      </label>
                    </div>
                  ))}
                  <div style={{ display: 'flex', gap: 10, alignItems: 'center', marginTop: 10, flexWrap: 'wrap' }}>
                    <span style={{ fontSize: '0.75rem', color: 'var(--muted)' }}>Last admission (minutes before close)</span>
                    <input
                      type="number"
                      min="0"
                      max="1440"
                      className="input"
                      style={{ width: 90 }}
                      value={lastAdmissionMinutes}
                      onChange={e => setLastAdmissionMinutes(e.target.value)}
                    />
                    <button className="btn btn-ghost" onClick={saveWeekHours} disabled={hoursSaving} style={{ marginLeft: 'auto' }}>
                      {hoursSaving ? 'Saving…' : 'Save weekly hours'}
                    </button>
                  </div>
                </>
              )}
            </>
          )}
        </div>
        <div className="field">
          <label style={{ display: 'flex', alignItems: 'center', gap: 8, cursor: 'pointer' }}>
            <input
              type="checkbox"
              checked={placeForm.trailheads_enabled}
              onChange={e => setPlaceForm({ ...placeForm, trailheads_enabled: e.target.checked })}
            />
            Enable trailheads
          </label>
          <span style={{ fontSize: '0.75rem', color: 'var(--muted)', marginTop: 4, display: 'block' }}>
            Show a Trailhead card with starting points and hiking routes on this spot. The spot's own
            location and check-in don't change.
          </span>
          {placeForm.trailheads_enabled && !placeForm.id && (
            <div style={{ fontSize: '0.8rem', color: 'var(--muted)', padding: '10px 12px', background: 'var(--surface-3)', borderRadius: 'var(--radius-sm)', marginTop: 10 }}>
              Save the spot first to add trailheads
            </div>
          )}
        </div>
        {placeForm.trailheads_enabled && savedPlace && (
          // The saved coordinates, not the form's: the map's spot marker
          // has to be where the backend routes to, and an unsaved edit to
          // the latitude above has not moved the spot yet.
          <TrailheadsPanel placeId={savedPlace.id} spot={{ latitude: savedPlace.latitude, longitude: savedPlace.longitude }} />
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
        {/* A saved spot only: a new one has no photos yet. */}
        {savedPlace && <TravellerPhotosPanel placeId={savedPlace.id} />}
      </Modal>

      {/* Category manager: add / rename / retime / delete */}
      <Modal
        isOpen={catModal}
        onClose={() => setCatModal(false)}
        title="Manage categories"
        footer={<button className="btn btn-ghost" onClick={() => setCatModal(false)}>Done</button>}
      >
        <p style={{ fontSize: '0.85rem', marginBottom: 14, marginTop: 0, color: 'var(--muted)' }}>
          Categories tag places on the map. Each has a default visit time (used by the
          itinerary builder) and the XP a traveller earns for completing a place of that type.
        </p>

        {/* Add new */}
        <div style={{ padding: 12, background: 'var(--surface-3)', borderRadius: 'var(--radius-sm)', marginBottom: 16 }}>
          <div style={{ fontWeight: 700, fontSize: '0.8rem', marginBottom: 8 }}>Add a category</div>
          <div className="cat-row">
            <input className="input" placeholder="Name (e.g. Museum)" value={newCat.name}
              style={{ padding: '7px 10px' }}
              onChange={e => setNewCat({ ...newCat, name: e.target.value })}
              onKeyDown={e => { if (e.key === 'Enter' && !catBusy) addCategory(); }} />
            <input className="input" type="number" min="0" step="5" title="Default visit minutes"
              style={{ width: 70, textAlign: 'center', padding: '7px 6px' }}
              value={newCat.minutes} onChange={e => setNewCat({ ...newCat, minutes: parseInt(e.target.value) || 0 })} />
            <input className="input" type="number" min="0" step="5" title="XP awarded"
              style={{ width: 70, textAlign: 'center', padding: '7px 6px' }}
              value={newCat.points} onChange={e => setNewCat({ ...newCat, points: parseInt(e.target.value) || 0 })} />
            <button className="btn btn-primary" onClick={addCategory} disabled={catBusy || !newCat.name.trim()}>
              <Plus size={15} /> Add
            </button>
          </div>
          {/* Column legend for the row above. It aligns to the fixed 70px
              tracks, so it is hidden once those stack — see .cat-row-legend. */}
          <div className="cat-row-legend">
            <span style={{ flex: 1 }}>name</span><span style={{ width: 70, textAlign: 'center' }}>min</span>
            <span style={{ width: 70, textAlign: 'center' }}>XP</span><span style={{ width: 62 }} />
          </div>
          {/* Its own line rather than a fifth .cat-row column: the rule needs a
              sentence to be usable, and a 70px track cannot hold one. */}
          <label style={WIDE_AREA_TOGGLE}>
            <input type="checkbox" checked={newCat.largeArea}
              onChange={e => setNewCat({ ...newCat, largeArea: e.target.checked })} />
            Wide area — check in from {LARGE_AREA_RADIUS_M} m away instead of {BASE_RADIUS_M} m
          </label>
        </div>

        {/* Existing */}
        <div style={{ fontWeight: 700, fontSize: '0.8rem', marginBottom: 8 }}>
          {/* No count while the load has failed: "(0)" is a claim about the
              data, and the one thing known here is that nothing is known. */}
          Existing categories{catError ? '' : ` (${categories.length})`}
        </div>
        <div style={{ maxHeight: 320, overflowY: 'auto', display: 'flex', flexDirection: 'column', gap: 8 }}>
          {catError ? (
            <LoadError message={catError} onRetry={fetchCategories} />
          ) : categories.length === 0 && (
            <div className="empty-state" style={{ padding: 20, fontSize: 13 }}>No categories yet — add one above.</div>
          )}
          {categories.map(cat => {
            const e = catEditing[cat.id] ?? { name: cat.name, minutes: cat.default_spending_minutes ?? 60, points: cat.points ?? 10,
                                              largeArea: !!cat.large_area };
            const dirty = e.name !== cat.name || e.minutes !== (cat.default_spending_minutes ?? 60) || e.points !== (cat.points ?? 10)
              || e.largeArea !== !!cat.large_area;
            return (
              <div key={cat.id} style={{ padding: '8px 10px', background: 'var(--surface-3)', borderRadius: 'var(--radius-sm)' }}>
                <div className="cat-row">
                  <input className="input" style={{ padding: '7px 10px' }} value={e.name}
                    onChange={ev => setCatEditing({ ...catEditing, [cat.id]: { ...e, name: ev.target.value } })} />
                  <input className="input" type="number" min="0" step="5" style={{ width: 70, textAlign: 'center', padding: '7px 6px' }}
                    value={e.minutes} onChange={ev => setCatEditing({ ...catEditing, [cat.id]: { ...e, minutes: parseInt(ev.target.value) || 0 } })} />
                  <input className="input" type="number" min="0" step="5" style={{ width: 70, textAlign: 'center', padding: '7px 6px' }}
                    value={e.points} onChange={ev => setCatEditing({ ...catEditing, [cat.id]: { ...e, points: parseInt(ev.target.value) || 0 } })} />
                  <div style={{ display: 'flex', gap: 6 }}>
                    <button className="btn btn-primary btn-sm" onClick={() => saveCategory(cat.id)} disabled={catBusy || !dirty} title="Save changes">
                      Save
                    </button>
                    <button className="icon-btn" onClick={() => setCatConfirmDel(catConfirmDel === cat.id ? null : cat.id)}
                      title="Delete category" style={{ color: 'var(--danger)' }}>
                      <Trash2 size={15} />
                    </button>
                  </div>
                </div>
                <label style={WIDE_AREA_TOGGLE}
                  title={`Check in from ${LARGE_AREA_RADIUS_M} m away instead of ${BASE_RADIUS_M} m`}>
                  {/* The name carries the category: every row's visible label
                      reads the same, so without it a screen reader announces
                      ten identical checkboxes. It opens with that visible
                      text, which is what voice control listens for. */}
                  <input type="checkbox" checked={e.largeArea}
                    aria-label={`Wide area (${LARGE_AREA_RADIUS_M} m check-in) for ${cat.name}`}
                    onChange={ev => setCatEditing({ ...catEditing, [cat.id]: { ...e, largeArea: ev.target.checked } })} />
                  Wide area ({LARGE_AREA_RADIUS_M} m check-in)
                </label>
                {catConfirmDel === cat.id && (
                  <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'flex-end', gap: 8, marginTop: 8, fontSize: '0.8rem' }}>
                    <span style={{ color: 'var(--muted)' }}>Delete "{cat.name}"? It will be removed from any places using it.</span>
                    <button className="btn btn-ghost btn-sm" onClick={() => setCatConfirmDel(null)} disabled={catBusy}>Cancel</button>
                    <button className="btn btn-sm" style={{ background: 'var(--danger)', borderColor: 'var(--danger)', color: '#fff' }}
                      onClick={() => removeCategory(cat.id)} disabled={catBusy}>Delete</button>
                  </div>
                )}
              </div>
            );
          })}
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
        {/* .form-group is not defined in index.css — this label/field pair
            was getting none of the spacing every other form in the panel has.
            .field is the real class. */}
        <div className="field">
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
