import time
import requests

NOMINATIM_REVERSE_URL = "https://nominatim.openstreetmap.org/reverse"

HEADERS = {
    "User-Agent": "SideQuestApp/1.0 (CSE299-Project)",
    "Accept-Language": "en",
}

CACHE_DURATION = 10 * 60  # 10 minutes
_reverse_cache: dict[tuple[float, float], tuple[float, dict]] = {}


def _format_place_name(data: dict, latitude: float, longitude: float) -> str:
    address = data.get("address") or {}
    parts = [
        address.get("amenity")
        or address.get("attraction")
        or address.get("road")
        or address.get("neighbourhood")
        or address.get("suburb"),
        address.get("suburb")
        or address.get("city_district")
        or address.get("town")
        or address.get("city"),
        address.get("country"),
    ]

    unique_parts: list[str] = []
    for part in parts:
        if part and part not in unique_parts:
            unique_parts.append(part)

    if unique_parts:
        return ", ".join(unique_parts)

    if data.get("display_name"):
        return str(data["display_name"])[:255]

    return f"{latitude:.5f}, {longitude:.5f}"


def get_place_name(latitude: float, longitude: float) -> dict:
    """Resolve latitude & longitude into a human-readable place name."""
    cache_key = (round(latitude, 3), round(longitude, 3))
    now = time.time()

    cached = _reverse_cache.get(cache_key)
    if cached and (now - cached[0] < CACHE_DURATION):
        return dict(cached[1])

    try:
        response = requests.get(
            NOMINATIM_REVERSE_URL,
            params={
                "lat": latitude,
                "lon": longitude,
                "format": "jsonv2",
                "addressdetails": 1,
            },
            headers=HEADERS,
            timeout=8,
        )
        response.raise_for_status()
        data = response.json()
        address = data.get("address") or {}

        result = {
            "place_name": _format_place_name(data, latitude, longitude),
            "city": (
                address.get("city")
                or address.get("town")
                or address.get("state_district")
                or address.get("state")
            ),
            "country": address.get("country"),
        }
        _reverse_cache[cache_key] = (now, result)
        return dict(result)

    except requests.RequestException:
        return {
            "place_name": f"{latitude:.5f}, {longitude:.5f}",
            "city": None,
            "country": None,
        }