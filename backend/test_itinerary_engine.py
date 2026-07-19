from main import build_itinerary, ItineraryBuildRequest, SpotReqSchema, StayLocationSchema, SessionLocal, seed_data

def test_itinerary_engine():
    seed_data()
    db = SessionLocal()
    try:
        req = ItineraryBuildRequest(
            place_ids=[
                SpotReqSchema(id=1, is_must_see=True),
                SpotReqSchema(id=2, is_must_see=False)
            ],
            start_datetime="2026-07-01T09:00:00",
            end_datetime="2026-07-02T18:00:00",
            touring_window_start="09:00",
            touring_window_end="18:00",
            stay_location=StayLocationSchema(lat=55.95, lon=-3.20, name="Test Base"),
            trip_type="round_trip",
            pace_preference="relaxed",
            travel_mode="driving",
            extra_buffer_minutes=15
        )
        data = build_itinerary(req, db)
        assert "days" in data
        print("Generated days count:", len(data["days"]))
        for d in data["days"]:
            print(f"Day {d['day_index']} ({d['date']}): {len(d['legs'])} legs")
            for leg in d['legs']:
                print("  -> leg:", leg['type'], leg.get('name') or leg.get('distance_km'))
        assert len(data["days"]) > 0
        print("Backend engine verified successfully!")
    finally:
        db.close()

if __name__ == "__main__":
    test_itinerary_engine()
