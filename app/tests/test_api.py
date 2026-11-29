import os
import uuid

os.environ["DATABASE_URL"] = "sqlite:///./test.db"
os.environ["APP_ENV"] = "dev"

import jwt  # noqa: E402
import pytest  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from payments.db import Base, engine  # noqa: E402
from payments.main import app  # noqa: E402

PASSWORD = "correct-horse-battery"


@pytest.fixture(autouse=True)
def fresh_db():
    Base.metadata.drop_all(engine)
    Base.metadata.create_all(engine)
    yield


@pytest.fixture
def client():
    with TestClient(app) as c:
        yield c


def _user(client, name):
    assert client.post("/auth/register", json={"username": name, "password": PASSWORD}).status_code == 201
    tok = client.post("/auth/login", json={"username": name, "password": PASSWORD}).json()["access_token"]
    return {"Authorization": f"Bearer {tok}"}


def _account(client, h, currency="USD", funds=None):
    acct = client.post("/accounts", json={"currency": currency}, headers=h).json()
    if funds:
        client.post(f"/accounts/{acct['id']}/deposit", json={"amount": funds}, headers=h)
    return acct["id"]


def _xfer(client, h, src, dst, amount, key=None):
    return client.post(
        "/transfers",
        json={"from_account": src, "to_account": dst, "amount": amount},
        headers={**h, "Idempotency-Key": key or uuid.uuid4().hex},
    )


def test_health(client):
    assert client.get("/healthz").json() == {"status": "ok"}
    assert client.get("/readyz").status_code == 200


def test_security_headers(client):
    r = client.get("/healthz")
    assert r.headers["X-Content-Type-Options"] == "nosniff"
    assert r.headers["X-Frame-Options"] == "DENY"
    assert "default-src 'none'" in r.headers["Content-Security-Policy"]
    assert r.headers["Cross-Origin-Resource-Policy"] == "same-origin"


def test_happy_path_transfer(client):
    h = _user(client, "alice")
    a, b = _account(client, h, funds="100.00"), _account(client, h)
    r = _xfer(client, h, a, b, "40.50")
    assert r.status_code == 201
    assert client.get(f"/accounts/{a}", headers=h).json()["balance"] == "59.50"
    assert client.get(f"/accounts/{b}", headers=h).json()["balance"] == "40.50"


def test_idempotent_transfer(client):
    h = _user(client, "alice")
    a, b = _account(client, h, funds="100"), _account(client, h)
    key = "retry-key-123"
    assert _xfer(client, h, a, b, "10", key).status_code == 201
    assert _xfer(client, h, a, b, "10", key).status_code == 201  # replay returns same txn
    assert client.get(f"/accounts/{a}", headers=h).json()["balance"] == "90.00"


def test_overdraft_rejected(client):
    h = _user(client, "alice")
    a, b = _account(client, h, funds="5"), _account(client, h)
    assert _xfer(client, h, a, b, "5.01").status_code == 422


@pytest.mark.parametrize("amount", ["-1", "0", "0.001", "1e9", "abc"])
def test_invalid_amounts_rejected(client, amount):
    h = _user(client, "alice")
    a, b = _account(client, h, funds="100"), _account(client, h)
    assert _xfer(client, h, a, b, amount).status_code == 422


# ---- security: authn / authz ----
def test_requires_auth(client):
    assert client.get("/accounts").status_code == 401


def test_rejects_alg_none_token(client):
    forged = jwt.encode({"sub": "1"}, key=None, algorithm="none")
    assert client.get("/accounts", headers={"Authorization": f"Bearer {forged}"}).status_code == 401


def test_rejects_wrong_secret_token(client):
    _user(client, "alice")
    forged = jwt.encode({"sub": "1"}, "attacker-secret-attacker-secret!!", algorithm="HS256")
    assert client.get("/accounts", headers={"Authorization": f"Bearer {forged}"}).status_code == 401


def test_idor_read_blocked(client):
    alice, mallory = _user(client, "alice"), _user(client, "mallory")
    a = _account(client, alice, funds="100")
    assert client.get(f"/accounts/{a}", headers=mallory).status_code == 404


def test_idor_transfer_from_victim_blocked(client):
    alice, mallory = _user(client, "alice"), _user(client, "mallory")
    victim = _account(client, alice, funds="100")
    thief = _account(client, mallory)
    assert _xfer(client, mallory, victim, thief, "50").status_code == 404
    assert client.get(f"/accounts/{victim}", headers=alice).json()["balance"] == "100.00"


def test_idempotency_key_not_replayable_by_other_user(client):
    alice, mallory = _user(client, "alice"), _user(client, "mallory")
    a, b = _account(client, alice, funds="100"), _account(client, alice)
    m = _account(client, mallory, funds="1")
    _xfer(client, alice, a, b, "10", "shared-key-1")
    assert _xfer(client, mallory, m, b, "1", "shared-key-1").status_code == 409


def test_login_does_not_enumerate_users(client):
    _user(client, "alice")
    bad_pw = client.post("/auth/login", json={"username": "alice", "password": "wrong-password-xx"})
    no_user = client.post("/auth/login", json={"username": "nobody", "password": "wrong-password-xx"})
    assert bad_pw.status_code == no_user.status_code == 401
    assert bad_pw.json() == no_user.json()


def test_weak_password_rejected(client):
    assert client.post("/auth/register", json={"username": "bob", "password": "short"}).status_code == 422


def test_secret_read_from_file(tmp_path, monkeypatch):
    from payments.config import _secret

    f = tmp_path / "jwt"
    f.write_text("s3cr3t-from-mounted-file\n")
    monkeypatch.setenv("JWT_SECRET_FILE", str(f))
    monkeypatch.setenv("JWT_SECRET", "env-value-should-lose")
    assert _secret("JWT_SECRET") == "s3cr3t-from-mounted-file"
