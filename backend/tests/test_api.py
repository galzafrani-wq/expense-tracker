import os

os.environ["DATABASE_URL"] = "sqlite:///./test.db"

import pytest
from fastapi.testclient import TestClient

from app.database import Base, engine
from app.main import app


@pytest.fixture(autouse=True)
def clean_db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    yield


@pytest.fixture
def client():
    with TestClient(app) as c:
        yield c


def test_health(client):
    res = client.get("/health")
    assert res.status_code == 200
    assert res.json() == {"status": "ok"}


def test_create_and_list_expense(client):
    res = client.post(
        "/api/expenses",
        json={"description": "Coffee", "amount": 14.5, "category": "Food"},
    )
    assert res.status_code == 201
    assert res.json()["id"] > 0

    items = client.get("/api/expenses").json()
    assert len(items) == 1
    assert items[0]["description"] == "Coffee"


def test_rejects_negative_amount(client):
    res = client.post(
        "/api/expenses",
        json={"description": "Bad", "amount": -5, "category": "Food"},
    )
    assert res.status_code == 422


def test_summary_by_category(client):
    for desc, amount, cat in [
        ("Bus", 6, "Transport"),
        ("Pizza", 50, "Food"),
        ("Coffee", 10, "Food"),
    ]:
        client.post("/api/expenses", json={"description": desc, "amount": amount, "category": cat})

    summary = {s["category"]: s for s in client.get("/api/summary").json()}
    assert summary["Food"]["total"] == 60
    assert summary["Food"]["count"] == 2
    assert summary["Transport"]["total"] == 6


def test_delete_expense(client):
    expense_id = client.post(
        "/api/expenses", json={"description": "Gym", "amount": 200, "category": "Health"}
    ).json()["id"]

    assert client.delete(f"/api/expenses/{expense_id}").status_code == 204
    assert client.delete(f"/api/expenses/{expense_id}").status_code == 404


def test_metrics_endpoint(client):
    client.get("/health")
    res = client.get("/metrics")
    assert res.status_code == 200
    assert "http_requests_total" in res.text


def test_business_metrics(client):
    client.post("/api/expenses", json={"description": "Taxi", "amount": 40, "category": " Travel "})
    body = client.get("/metrics").text
    # category is normalized (trimmed + lowercased) before becoming a label
    assert 'expenses_created_total{category="travel"}' in body
    assert 'expenses_amount_total{category="travel"}' in body


def test_category_label_cardinality_is_capped():
    from app import metrics

    metrics._seen.clear()
    labels = {metrics.category_label(f"cat-{i}") for i in range(metrics.MAX_CATEGORIES + 5)}
    assert len(labels) == metrics.MAX_CATEGORIES + 1  # 20 real categories + "other"
    assert "other" in labels
    assert metrics.category_label("cat-0") == "cat-0"  # already-seen labels keep their value
    metrics._seen.clear()


def test_database_url_escapes_generated_passwords(monkeypatch):
    from app.database import database_url

    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.setenv("DB_HOST", "db.example.internal")
    monkeypatch.setenv("DB_PASSWORD", "p@ss:w#rd%/?")
    monkeypatch.setenv("DB_SSLMODE", "require")
    url = database_url()
    assert url.password == "p@ss:w#rd%/?"  # kept intact, not split at ':' or '#'
    assert url.host == "db.example.internal"
    assert url.query["sslmode"] == "require"
    assert "p%40ss%3Aw%23rd%25%2F%3F" in url.render_as_string(hide_password=False)
