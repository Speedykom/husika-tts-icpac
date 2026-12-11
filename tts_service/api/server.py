"""FastAPI TTS service for HUSIKA — Sprint 1 skeleton."""

import asyncio
import logging
import os
import shutil
from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import AsyncIterator, Optional

from fastapi import (
    Depends,
    FastAPI,
    File,
    HTTPException,
    Query,
    Request,
    UploadFile,
    status,
)
from fastapi.middleware.cors import CORSMiddleware
from fastapi.openapi.docs import get_swagger_ui_html
from fastapi.openapi.utils import get_openapi
from fastapi.responses import HTMLResponse
from fastapi.security import OAuth2PasswordBearer, OAuth2PasswordRequestForm
from fastapi.staticfiles import StaticFiles
from jose import JWTError, jwt

from ..auth import UserStore
from ..db import _db
from ..engines.engine_router import EngineRouter
from ..logging_config import configure_logging
from ..ratings import RatingsStore
from .schemas import (
    CreateUserRequest,
    RatingRequest,
    RatingResponse,
    ResetPasswordRequest,
    TokenResponse,
    TTSRequest,
    TTSResponse,
    UserRecord,
)

configure_logging()
logger = logging.getLogger(__name__)

# Auth configuration
_JWT_SECRET = os.environ.get("JWT_SECRET", "change-before-deploying")
_JWT_ALGORITHM = "HS256"
_ACCESS_TOKEN_EXPIRE_MINUTES = 30

_API_KEY = os.environ.get("API_KEY", "")

_oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/auth/login", auto_error=False)
_user_store = UserStore()

# Log retention: prune rows older than LOG_RETENTION_DAYS (0 disables pruning)
# every LOG_PRUNE_INTERVAL_HOURS while the service runs, keeping the shared
# SQLite database bounded.
_LOG_RETENTION_DAYS = int(os.environ.get("LOG_RETENTION_DAYS", "30"))
_LOG_PRUNE_INTERVAL_HOURS = float(os.environ.get("LOG_PRUNE_INTERVAL_HOURS", "24"))


async def _prune_logs_periodically() -> None:
    """Prune old log rows on startup and then once per interval, forever."""
    while True:
        try:
            # Run the blocking SQLite delete off the event loop.
            deleted = await asyncio.to_thread(_db.prune_logs, _LOG_RETENTION_DAYS)
            if deleted:
                logger.info(
                    "Pruned old log rows",
                    extra={
                        "event": "logs_pruned",
                        "deleted": deleted,
                        "retention_days": _LOG_RETENTION_DAYS,
                    },
                )
        except Exception:
            logger.exception("Log pruning failed")
        await asyncio.sleep(_LOG_PRUNE_INTERVAL_HOURS * 3600)


@asynccontextmanager
async def _lifespan(_app: FastAPI) -> AsyncIterator[None]:
    """Run the background log-pruning job for the lifetime of the app."""
    prune_task = (
        asyncio.create_task(_prune_logs_periodically())
        if _LOG_RETENTION_DAYS > 0
        else None
    )
    try:
        yield
    finally:
        if prune_task is not None:
            prune_task.cancel()
            try:
                await prune_task
            except asyncio.CancelledError:
                pass


def _create_token(username: str) -> str:
    expire = datetime.now(tz=timezone.utc) + timedelta(
        minutes=_ACCESS_TOKEN_EXPIRE_MINUTES
    )
    return jwt.encode(
        {"sub": username, "exp": expire}, _JWT_SECRET, algorithm=_JWT_ALGORITHM
    )


def _validate_jwt(token: str) -> Optional[dict]:
    """Return user dict if token is valid, else None."""
    try:
        payload = jwt.decode(token, _JWT_SECRET, algorithms=[_JWT_ALGORITHM])
        username: Optional[str] = payload.get("sub")
        if not username:
            return None
        return _user_store.get_user(username)
    except JWTError:
        return None


async def _require_auth(token: str = Depends(_oauth2_scheme)) -> dict:
    """JWT-only auth — used for the login endpoint itself."""
    user = _validate_jwt(token) if token else None
    if not user:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired token",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return user


async def _require_any_auth(request: Request) -> None:
    """Accept either a valid X-API-Key header or a valid Bearer JWT."""
    api_key = request.headers.get("X-API-Key")
    if api_key and _API_KEY and api_key == _API_KEY:
        return
    auth = request.headers.get("Authorization", "")
    if auth.startswith("Bearer "):
        if _validate_jwt(auth[7:]):
            return
    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Provide a valid X-API-Key header or Bearer token",
        headers={"WWW-Authenticate": "Bearer"},
    )


_DESCRIPTION = """\
Multilingual Text-to-Speech for the IGAD borderlands early warning system.

## Authentication

Pass your API key in every request:

```
X-API-Key: hsk_your_key_here
```

Generate a key once with:

```bash
python scripts/generate_api_key.py
```

Then add `API_KEY=hsk_...` to your `.env` file.

Alternatively, obtain a short-lived JWT via `POST /auth/login` and send it as\
 `Authorization: Bearer <token>`.

## Supported Languages

| Code | Language    | Engine |
|------|-------------|--------|
| `swa` | Swahili    | Piper  |
| `amh` | Amharic    | MMS    |
| `ara` | Arabic     | Piper  |
| `som` | Somali     | MMS    |
| `orm` | Oromo      | MMS    |
| `tir` | Tigrinya   | MMS    |
| `lug` | Luganda    | MMS    |
| `kin` | Kinyarwanda | MMS   |
| `rn`  | Kirundi    | MMS    |
| `nue` | Nuer       | MMS    |
| `din` | Dinka      | MMS    |
| `pko` | Pokoot     | MMS    |
| `tuv` | Turkana    | Coqui VITS |
| `kdj` | Karamojong | Coqui VITS |
| `en`  | English    | Piper  |
| `fr`  | French     | Piper  |

## Audio Format

Responses contain a base64-encoded **16-bit PCM WAV** file. Decode with:

```python
import base64, wave, io
audio = base64.b64decode(response["audio_base64"])
# audio is a valid WAV binary — write to file or stream directly
```
"""

app = FastAPI(
    title="Husika TTS API",
    description=_DESCRIPTION,
    version="0.1.0",
    lifespan=_lifespan,
    docs_url=None,
    openapi_tags=[
        {"name": "TTS", "description": "Text-to-speech synthesis endpoints"},
        {"name": "Auth", "description": "Obtain a short-lived JWT Bearer token"},
        {
            "name": "Ratings",
            "description": "Submit and query synthesis quality ratings",
        },
        {"name": "Health", "description": "Service health and language metadata"},
    ],
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],  # TODO: restrict origins for production
    allow_methods=["*"],
    allow_headers=["*"],
)

router = EngineRouter()
ratings_store = RatingsStore()


def _custom_openapi() -> dict:
    if app.openapi_schema:
        return app.openapi_schema
    schema = get_openapi(
        title=app.title,
        version=app.version,
        description=app.description,
        routes=app.routes,
        tags=app.openapi_tags,
    )
    schema.setdefault("components", {})
    schema["components"]["securitySchemes"] = {
        "ApiKeyAuth": {
            "type": "apiKey",
            "in": "header",
            "name": "X-API-Key",
            "description": (
                "Paste **only the key value** "
                "(e.g. `hsk_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx`). "
                "Do **not** include `API_KEY=`. "
                "Generate a new key with: `python scripts/generate_api_key.py`."
            ),
        },
        "BearerAuth": {
            "type": "http",
            "scheme": "bearer",
            "bearerFormat": "JWT",
            "description": "Short-lived JWT obtained from `POST /auth/login`.",
        },
    }
    schema["security"] = [{"ApiKeyAuth": []}, {"BearerAuth": []}]
    app.openapi_schema = schema
    return schema


app.openapi = _custom_openapi

_TTS_AUDIO_SCRIPT = """<script>
(function () {
  'use strict';

  var _origFetch = window.fetch;
  window.fetch = function (input, init) {
    var url = typeof input === 'string' ? input
            : (input && input.url) ? input.url : '';
    var result = _origFetch.apply(this, arguments);
    if (/\\/tts(\\?.*)?$/.test(url)) {
      result.then(function (resp) {
        resp.clone().json().then(function (body) {
          if (body && body.audio_base64) {
            _showPlayer(body.audio_base64);
          }
        }).catch(function () {});
      }).catch(function () {});
    }
    return result;
  };

  function _showPlayer(audio64) {
    /* Remove any previous player so re-executing gives a fresh one. */
    var old = document.getElementById('tts-float-player');
    if (old) old.remove();

    var panel = document.createElement('div');
    panel.id = 'tts-float-player';
    panel.style.cssText = [
      'position:fixed', 'bottom:24px', 'right:24px', 'z-index:99999',
      'background:#fff', 'border:1px solid #ccc', 'border-radius:10px',
      'padding:16px 16px 12px', 'box-shadow:0 4px 24px rgba(0,0,0,.18)',
      'width:330px', 'font-family:sans-serif'
    ].join(';');

    var header = document.createElement('div');
    header.style.cssText = 'display:flex;justify-content:space-between;align-items:center;margin-bottom:10px;';

    var title = document.createElement('span');
    title.textContent = '\\u25B6 TTS Audio Preview';
    title.style.cssText = 'font-weight:700;font-size:13px;color:#3b4151;';

    var closeBtn = document.createElement('button');
    closeBtn.textContent = '\\u2715';
    closeBtn.title = 'Close';
    closeBtn.style.cssText = [
      'border:none', 'background:none', 'cursor:pointer',
      'font-size:15px', 'color:#888', 'padding:0 2px', 'line-height:1'
    ].join(';');
    closeBtn.onclick = function () { panel.remove(); };

    var audio = document.createElement('audio');
    audio.controls = true;
    audio.autoplay = true;
    audio.style.cssText = 'width:100%;display:block;';
    audio.src = 'data:audio/wav;base64,' + audio64;

    header.appendChild(title);
    header.appendChild(closeBtn);
    panel.appendChild(header);
    panel.appendChild(audio);
    document.body.appendChild(panel);
  }
})();
</script>"""


@app.get("/docs", include_in_schema=False)
async def custom_swagger_ui() -> HTMLResponse:
    base = get_swagger_ui_html(openapi_url=app.openapi_url, title=app.title)
    html = base.body.decode()
    html = html.replace("</body>", _TTS_AUDIO_SCRIPT + "</body>")
    return HTMLResponse(html)


# Auth endpoints


@app.post("/auth/login", response_model=TokenResponse, tags=["Auth"])
async def login(form: OAuth2PasswordRequestForm = Depends()) -> TokenResponse:
    """Exchange username + password for a Bearer JWT."""
    user = _user_store.authenticate(form.username, form.password)
    if not user:
        logger.warning(
            "login failed",
            extra={"event": "login_failed", "username": form.username},
        )
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect username or password",
            headers={"WWW-Authenticate": "Bearer"},
        )
    logger.info(
        "login succeeded",
        extra={
            "event": "login",
            "username": user["username"],
            "is_admin": bool(user.get("is_admin", False)),
        },
    )
    return TokenResponse(
        access_token=_create_token(user["username"]),
        is_admin=bool(user.get("is_admin", False)),
    )


async def _require_admin(user: dict = Depends(_require_auth)) -> dict:
    """FastAPI dependency — validates JWT and asserts the user is an admin."""
    if not user.get("is_admin"):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Admin access required",
        )
    return user


# Serve the web-ui directory at /ui
web_ui_path = Path(__file__).resolve().parent.parent.parent / "web-ui"
if web_ui_path.is_dir():
    app.mount("/ui", StaticFiles(directory=str(web_ui_path), html=True), name="web-ui")


@app.post(
    "/tts",
    response_model=TTSResponse,
    tags=["TTS"],
    summary="Synthesize speech",
    response_description="Base64-encoded WAV audio with synthesis metadata",
)
async def synthesize(
    request: TTSRequest,
    _auth: None = Depends(_require_any_auth),
) -> TTSResponse:
    """Synthesize speech from text in the given language."""
    try:
        engine, lang_code = router.select_engine(request.lang_code)
        result = await engine.synthesize(
            text=request.text,
            language_code=lang_code,
            speed=request.speed,
        )
        logger.info(
            "synthesis completed",
            extra={
                "event": "synthesis",
                "requested_lang": request.lang_code,
                "resolved_lang": lang_code,
                "engine": result["engine"],
                "chars": len(request.text),
                "speed": request.speed,
            },
        )
        return TTSResponse(
            audio_base64=result["audio_base64"],
            format=result["format"],
            sample_rate=result["sample_rate"],
            lang_code=request.lang_code,
            engine=result["engine"],
        )
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    except Exception:
        logger.error(
            "synthesis failed",
            exc_info=True,
            extra={"event": "synthesis_failed", "requested_lang": request.lang_code},
        )
        raise HTTPException(status_code=500, detail="Synthesis failed")


@app.get("/health", tags=["Health"], summary="Health check")
async def health_check() -> dict:
    """Returns `{"status": "ok"}` when the service is running."""
    return {"status": "ok", "service": "husika-tts"}


@app.get("/languages", tags=["Health"], summary="List supported languages")
async def list_languages() -> dict:
    """Returns metadata for every supported language including engine and model info."""
    return router.get_language_info()


@app.post(
    "/ratings",
    response_model=RatingResponse,
    status_code=200,
    tags=["Ratings"],
    summary="Submit a quality rating",
)
async def submit_rating(
    request: RatingRequest,
    _auth: None = Depends(_require_any_auth),
) -> RatingResponse:
    """Record a quality rating for a synthesized phrase (history is kept)."""
    record = ratings_store.add(
        reviewer=request.reviewer,
        language=request.language,
        phrase=request.phrase,
        rating=request.rating,
        comment=request.comment,
        audio_file=getattr(request, "audio_file", None),
    )
    logger.info(
        "rating saved",
        extra={
            "event": "rating_saved",
            "reviewer": request.reviewer,
            "language": request.language,
            "rating": request.rating,
            "has_comment": bool(request.comment),
            "has_audio": bool(getattr(request, "audio_file", None)),
        },
    )
    return RatingResponse(
        id=record["id"],
        reviewer=record["reviewer"],
        language=record["language"],
        phrase=record["phrase"],
        rating=int(record["rating"]),
        comment=record["comment"] or None,
        timestamp=record["timestamp"],
        audio_file=record.get("audio_file"),
    )


@app.get(
    "/ratings",
    response_model=list[RatingResponse],
    tags=["Ratings"],
    summary="Query ratings",
)
async def get_ratings(
    language: Optional[str] = Query(None, description="Filter by language code"),
    reviewer: Optional[str] = Query(None, description="Filter by reviewer name"),
    phrase: Optional[str] = Query(None, description="Filter by exact phrase"),
    _auth: None = Depends(_require_any_auth),
) -> list[RatingResponse]:
    """Query stored ratings, optionally filtered."""
    rows = ratings_store.query(language=language, reviewer=reviewer, phrase=phrase)
    return [
        RatingResponse(
            id=r["id"],
            reviewer=r["reviewer"],
            language=r["language"],
            phrase=r["phrase"],
            rating=int(r["rating"]),
            comment=r["comment"] or None,
            timestamp=r["timestamp"],
            audio_file=r.get("audio_file"),
        )
        for r in rows
    ]


# ── Admin endpoints ──────────────────────────────────────────────────────────


@app.get("/admin/users", response_model=list[UserRecord])
async def admin_list_users(_admin: dict = Depends(_require_admin)) -> list[UserRecord]:
    """List all users (no password hashes)."""
    return [UserRecord(**u) for u in _user_store.list_users()]


@app.post("/admin/users", response_model=UserRecord, status_code=201)
async def admin_create_user(
    request: CreateUserRequest, _admin: dict = Depends(_require_admin)
) -> UserRecord:
    """Create a new user."""
    try:
        result = _user_store.create_user(
            username=request.username,
            password=request.password,
            is_admin=request.is_admin,
        )
    except ValueError as e:
        raise HTTPException(status_code=409, detail=str(e))
    user = _user_store.get_user(result["username"])
    logger.info(
        "user created",
        extra={
            "event": "user_created",
            "username": user["username"],
            "is_admin": user["is_admin"],
            "by": _admin["username"],
        },
    )
    return UserRecord(
        username=user["username"],
        is_admin=user["is_admin"],
        created_at=user["created_at"],
    )


@app.post("/admin/users/{username}/reset-password", status_code=204)
async def admin_reset_password(
    username: str,
    request: ResetPasswordRequest,
    _admin: dict = Depends(_require_admin),
) -> None:
    """Set a new password for the given user."""
    if not _user_store.update_password(username, request.password):
        raise HTTPException(status_code=404, detail=f"User '{username}' not found")
    logger.info(
        "password reset",
        extra={
            "event": "password_reset",
            "username": username,
            "by": _admin["username"],
        },
    )


@app.delete("/admin/users/{username}", status_code=204)
async def admin_delete_user(
    username: str, admin: dict = Depends(_require_admin)
) -> None:
    """Delete a user. An admin cannot delete their own account."""
    if username.lower() == admin["username"].lower():
        raise HTTPException(status_code=400, detail="Cannot delete your own account")
    if not _user_store.delete_user(username):
        raise HTTPException(status_code=404, detail=f"User '{username}' not found")
    logger.info(
        "user deleted",
        extra={"event": "user_deleted", "username": username, "by": admin["username"]},
    )


@app.post("/upload-audio")
async def upload_audio(
    file: UploadFile = File(...), _user: dict = Depends(_require_auth)
):
    """Accept an audio file upload and store it in /data/uploads."""
    uploads_dir = Path(__file__).resolve().parent.parent.parent / "data" / "uploads"
    uploads_dir.mkdir(parents=True, exist_ok=True)
    # Use a timestamped filename to avoid collisions
    ext = Path(file.filename).suffix or ".wav"
    fname = f"audio_{datetime.now(tz=timezone.utc).strftime('%Y%m%dT%H%M%S%f')}{ext}"
    dest = uploads_dir / fname
    with dest.open("wb") as out_file:
        shutil.copyfileobj(file.file, out_file)
    logger.info(
        "audio uploaded",
        extra={
            "event": "audio_upload",
            "username": _user["username"],
            "file": f"uploads/{fname}",
            "size_bytes": dest.stat().st_size,
        },
    )
    return {"audio_file": f"uploads/{fname}"}


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host="0.0.0.0", port=8000)
