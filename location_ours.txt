
import json
from urllib.parse import urlencode
from urllib.request import Request, urlopen


def get_place_name(latitude: float, longitude: float) -> dict:
    """Get a readable place name using OpenStreetMap Nominatim."""

    fallback = {
        "place_name": f"{latitude:.5f}, {longitude:.5f}",
        "city": "",
        "country": "",
    }

    try:
        params = urlencode({
            "lat": latitude,
            "lon": longitude,
            "format": "jsonv2",
            "zoom": 16,
        })

        url = f"https://nominatim.openstreetmap.org/reverse?{params}"

        request = Request(
            url,
            headers={"User-Agent": "SideQuest/1.0"}
        )

        with urlopen(request, timeout=4) as response:
            data = json.loads(response.read().decode("utf-8"))

        address = data.get("address", {})

        city = (
            address.get("city")
            or address.get("town")
            or address.get("village")
            or address.get("suburb")
            or ""
        )

        country = address.get("country", "")

        return {
            "place_name": data.get("display_name") or fallback["place_name"],
            "city": city,
            "country": country,
        }

    except Exception:
        return fallback
