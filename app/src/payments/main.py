"""Secure Payments API — a small ledger service modelled on an enterprise-critical app.

Security controls exercised here (and verified by tests / DAST):
  * argon2 password hashing, short-lived JWTs with a pinned algorithm
  * object-level authorisation on every account access (no IDOR)
  * idempotent, atomic transfers with row locks and a DB-level balance constraint
  * strict input validation (Pydantic), Decimal money, no float
  * security headers on every response, no stack traces leaked
"""
from decimal import Decimal
from contextlib import asynccontextmanager
from typing import Annotated

from fastapi import Depends, FastAPI, Header, HTTPException, Request, status
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
from sqlalchemy import select, text
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from .auth import create_token, current_user, hash_password, verify_password
from .config import get_settings
from .db import Account, Transfer, User, get_session, init_db

settings = get_settings()


@asynccontextmanager
async def lifespan(_: FastAPI):
    init_db()
    yield


app = FastAPI(
    lifespan=lifespan,
    title="Secure Payments API",
    version="1.0.0",
    docs_url=None if settings.env == "prod" else "/docs",
    redoc_url=None,
)

Money = Annotated[Decimal, Field(gt=0, le=Decimal("1000000"), max_digits=18, decimal_places=2)]


# ---------- schemas ----------
class Credentials(BaseModel):
    username: str = Field(min_length=3, max_length=64, pattern=r"^[a-zA-Z0-9_.-]+$")
    password: str = Field(min_length=12, max_length=128)


class TokenOut(BaseModel):
    access_token: str
    token_type: str = "bearer"


class AccountIn(BaseModel):
    currency: str = Field(pattern=r"^(USD|EUR|GBP|INR)$")


class AccountOut(BaseModel):
    id: int
    currency: str
    balance: Decimal


class DepositIn(BaseModel):
    amount: Money


class TransferIn(BaseModel):
    from_account: int = Field(gt=0)
    to_account: int = Field(gt=0)
    amount: Money


class TransferOut(BaseModel):
    id: int
    from_account: int
    to_account: int
    amount: Decimal


# ---------- middleware / handlers ----------
@app.middleware("http")
async def security_headers(request: Request, call_next):
    response = await call_next(request)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["X-Frame-Options"] = "DENY"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["Content-Security-Policy"] = "default-src 'none'; frame-ancestors 'none'"
    response.headers["Strict-Transport-Security"] = "max-age=63072000; includeSubDomains"
    response.headers["Cache-Control"] = "no-store"
    response.headers["Permissions-Policy"] = "geolocation=(), camera=(), microphone=()"
    response.headers["Cross-Origin-Resource-Policy"] = "same-origin"
    response.headers["Cross-Origin-Opener-Policy"] = "same-origin"
    return response


@app.exception_handler(Exception)
async def unhandled(_: Request, __: Exception) -> JSONResponse:
    # Never leak stack traces / internals to clients.
    return JSONResponse(status_code=500, content={"detail": "Internal server error"})


def _owned_account(session: Session, account_id: int, user: User, lock: bool = False) -> Account:
    stmt = select(Account).where(Account.id == account_id, Account.owner_id == user.id)
    if lock:
        stmt = stmt.with_for_update()
    acct = session.scalar(stmt)
    if acct is None:
        # 404 (not 403) so attackers can't probe which account IDs exist
        raise HTTPException(status_code=404, detail="Account not found")
    return acct


# ---------- routes ----------
@app.get("/healthz", include_in_schema=False)
def healthz() -> dict:
    return {"status": "ok"}


@app.get("/readyz", include_in_schema=False)
def readyz(session: Session = Depends(get_session)) -> dict:
    session.execute(text("SELECT 1"))
    return {"status": "ready"}


@app.post("/auth/register", status_code=201)
def register(body: Credentials, session: Session = Depends(get_session)) -> dict:
    session.add(User(username=body.username, password_hash=hash_password(body.password)))
    try:
        session.commit()
    except IntegrityError:
        session.rollback()
        raise HTTPException(status_code=409, detail="Username unavailable") from None
    return {"status": "created"}


@app.post("/auth/login", response_model=TokenOut)
def login(body: Credentials, session: Session = Depends(get_session)) -> TokenOut:
    user = session.scalar(select(User).where(User.username == body.username))
    if not verify_password(user.password_hash if user else None, body.password):
        raise HTTPException(status_code=401, detail="Invalid username or password")
    return TokenOut(access_token=create_token(user.id))


@app.post("/accounts", response_model=AccountOut, status_code=201)
def create_account(
    body: AccountIn, user: User = Depends(current_user), session: Session = Depends(get_session)
) -> Account:
    acct = Account(owner_id=user.id, currency=body.currency, balance=Decimal("0"))
    session.add(acct)
    session.commit()
    return acct


@app.get("/accounts", response_model=list[AccountOut])
def list_accounts(user: User = Depends(current_user), session: Session = Depends(get_session)):
    return session.scalars(select(Account).where(Account.owner_id == user.id)).all()


@app.get("/accounts/{account_id}", response_model=AccountOut)
def get_account(
    account_id: int, user: User = Depends(current_user), session: Session = Depends(get_session)
) -> Account:
    return _owned_account(session, account_id, user)


@app.post("/accounts/{account_id}/deposit", response_model=AccountOut)
def deposit(
    account_id: int,
    body: DepositIn,
    user: User = Depends(current_user),
    session: Session = Depends(get_session),
) -> Account:
    acct = _owned_account(session, account_id, user, lock=True)
    acct.balance += body.amount
    session.commit()
    return acct


@app.post("/transfers", response_model=TransferOut, status_code=201)
def transfer(
    body: TransferIn,
    idempotency_key: Annotated[str, Header(min_length=8, max_length=64, pattern=r"^[A-Za-z0-9-]+$")],
    user: User = Depends(current_user),
    session: Session = Depends(get_session),
) -> Transfer:
    existing = session.scalar(select(Transfer).where(Transfer.idempotency_key == idempotency_key))
    if existing is not None:
        src = session.scalar(select(Account).where(Account.id == existing.from_account))
        if src is None or src.owner_id != user.id:
            raise HTTPException(status_code=409, detail="Idempotency key already used")
        return existing

    if body.from_account == body.to_account:
        raise HTTPException(status_code=422, detail="Cannot transfer to the same account")

    # Lock rows in a consistent order to avoid deadlocks between concurrent transfers.
    first, second = sorted([body.from_account, body.to_account])
    locked = {
        a.id: a
        for a in session.scalars(
            select(Account).where(Account.id.in_([first, second])).order_by(Account.id).with_for_update()
        )
    }
    src, dst = locked.get(body.from_account), locked.get(body.to_account)
    if src is None or src.owner_id != user.id or dst is None:
        raise HTTPException(status_code=404, detail="Account not found")
    if src.currency != dst.currency:
        raise HTTPException(status_code=422, detail="Currency mismatch")
    if src.balance < body.amount:
        raise HTTPException(status_code=422, detail="Insufficient funds")

    src.balance -= body.amount
    dst.balance += body.amount
    txn = Transfer(
        from_account=src.id, to_account=dst.id, amount=body.amount, idempotency_key=idempotency_key
    )
    session.add(txn)
    try:
        session.commit()
    except IntegrityError:
        session.rollback()
        raise HTTPException(status_code=409, detail="Conflicting transfer") from None
    return txn
