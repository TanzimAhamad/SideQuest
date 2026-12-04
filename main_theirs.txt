from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import inspect, text

from app.database import Base, engine

# Import models so SQLAlchemy registers their tables
from app.models import User, ChatMessage, LiveLocation

# Existing routers
from app.routers.auth import router as auth_router
from app.routers.chat import router as chat_router
from app.routers.message import router as messages_router
from app.routers.groups import router as groups_router
from app.routers.private_chat import router as private_chat_router

# SideQuest routers
from app.routers.sidequests import router as sidequests_router
from app.routers.vote import router as vote_router

# Activity routers
from app.routers.movies import router as movies_router
from app.routers.weather import router as weather_router
from app.routers.live_location import router as live_location_router

# New features from teammate
from app.routers.games import router as games_router
from app.routers.foodpanda import router as foodpanda_router
from app.routers.toggi import router as toggi_router


def _ensure_sidequest_weather_columns() -> None:
    """Safely add weather-related columns if the sidequests table already existed."""
    inspector = inspect(engine)

    if "sidequests" not in inspector.get_table_names():
        return

    existing_cols = {col["name"] for col in inspector.get_columns("sidequests")}

    with engine.begin() as conn:
        if "location" not in existing_cols:
            conn.execute(
                text("ALTER TABLE sidequests ADD COLUMN location VARCHAR(150)")
            )

        if "weather_forecast" not in existing_cols:
            conn.execute(
                text("ALTER TABLE sidequests ADD COLUMN weather_forecast JSON")
            )


@asynccontextmanager
async def lifespan(app: FastAPI):
    try:
        Base.metadata.create_all(bind=engine)
        _ensure_sidequest_weather_columns()
        print("Database tables initialized successfully.")
    except Exception as exc:
        print(f"Warning: Could not connect to database on startup: {exc}")
        print(
            "API is running, but database operations may fail until the database is available."
        )

    yield


app = FastAPI(title="SideQuest API", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Register routers
app.include_router(auth_router)
app.include_router(messages_router)
app.include_router(groups_router)
app.include_router(chat_router)
app.include_router(private_chat_router)

app.include_router(sidequests_router)
app.include_router(vote_router)

app.include_router(games_router)
app.include_router(movies_router)
app.include_router(foodpanda_router)
app.include_router(toggi_router)

app.include_router(weather_router)
app.include_router(live_location_router)


@app.get("/")
def root():
    return {"message": "SideQuest API is running"}


@app.get("/db-check")
def check_database():
    try:
        with engine.connect() as connection:
            connection.execute(text("SELECT 1"))

        return {"database_connected": True}

    except Exception as exc:
        return {
            "database_connected": False,
            "error": str(exc),
        }