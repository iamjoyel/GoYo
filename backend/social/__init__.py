"""Travelling together: the rules behind groups and shared trips.

Pure package, like itinerary/ and trails/ (doctrine rule 1): no FastAPI,
SQLAlchemy or Pydantic, standard library only, and it never imports main.
main.py reads the rows, asks these functions what is allowed, and turns a
refusal into an answer, so every rule is testable without a database.
"""
