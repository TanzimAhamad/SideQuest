"""Public listing parser for Blockbuster Cinemas.

The integration reads publicly visible movie and schedule pages only. It does
not log in, reserve seats, or submit ticket purchases. Always verify prices and
availability on the official booking page before confirming an outing.
"""
from __future__ import annotations

import re
from urllib.parse import urljoin, urlparse

import requests
from bs4 import BeautifulSoup, Tag

BASE_URL = "https://blockbusterbd.com"
NOW_SHOWING_URL = f"{BASE_URL}/"
SCHEDULE_URL = f"{BASE_URL}/Schedule"
HEADERS = {
    "User-Agent": "Mozilla/5.0 (compatible; SideQuestAcademicProject/1.0)",
    "Accept": "text/html,application/xhtml+xml",
}
TIME_RE = re.compile(r"\b(\d{1,2}:\d{2}\s*(?:AM|PM))\b", re.IGNORECASE)
MOVIE_ID_RE = re.compile(r"/movie-details/([^/?#]+)", re.IGNORECASE)
OLD_MOVIE_ID_RE = re.compile(r"/Movies/Details/([^/?#]+)", re.IGNORECASE)


def fetch_page(url: str) -> BeautifulSoup:
    response = requests.get(url, headers=HEADERS, timeout=20)
    response.raise_for_status()
    return BeautifulSoup(response.text, "html.parser")


def _absolute(url: str | None, base: str = BASE_URL) -> str | None:
    if not url:
        return None
    return urljoin(base, url.strip())


IMAGE_ATTRIBUTES = (
    "src", "data-src", "data-lazy-src", "data-original", "data-original-src",
    "data-image", "data-img", "data-poster", "data-background", "data-bg",
    "poster",
)


def _image_url_from_node(node: Tag) -> str | None:
    """Read common eager/lazy image attributes and CSS background URLs."""
    for key in IMAGE_ATTRIBUTES:
        value = node.get(key)
        if value and not str(value).strip().startswith("data:"):
            candidate = str(value).strip()
            if candidate.startswith("//"):
                candidate = "https:" + candidate
            return _absolute(candidate)

    # Responsive images often keep the real poster only in srcset.
    srcset = node.get("srcset") or node.get("data-srcset")
    if srcset:
        candidates = []
        for item in str(srcset).split(","):
            parts = item.strip().split()
            if parts:
                candidates.append(parts[0])
        if candidates:
            candidate = candidates[-1]
            if candidate.startswith("//"):
                candidate = "https:" + candidate
            if not candidate.startswith("data:"):
                return _absolute(candidate)

    style = str(node.get("style", ""))
    match = re.search(r"url\(\s*(['\"]?)(.*?)\1\s*\)", style, re.IGNORECASE)
    if match:
        candidate = match.group(2).strip()
        if candidate.startswith("//"):
            candidate = "https:" + candidate
        return _absolute(candidate)
    return None


def _image_from(container: Tag | None, title: str | None = None) -> str | None:
    """Find a poster in the movie card, including lazy and responsive markup.

    Blockbuster's poster may be attached to a sibling/ancestor card element,
    rather than the booking link itself. Search the compact card's descendants
    and score image metadata against the movie title to avoid picking logos.
    """
    if container is None:
        return None

    nodes = [container, *container.select("img, picture, source, [style], [data-src], [data-lazy-src], [data-bg], [data-poster]")]
    normalized_title = re.sub(r"[^a-z0-9]+", " ", (title or "").casefold()).strip()
    scored: list[tuple[int, str]] = []
    for node in nodes:
        url = _image_url_from_node(node)
        if not url:
            continue
        meta = " ".join(str(node.get(key, "")) for key in ("alt", "title", "class", "id", "aria-label", "data-testid"))
        meta = re.sub(r"[^a-z0-9]+", " ", meta.casefold())
        url_meta = re.sub(r"[^a-z0-9]+", " ", url.casefold())
        if any(term in f"{meta} {url_meta}" for term in ("logo", "icon", "visa", "mastercard", "bkash", "nagad", "payment")):
            continue
        score = 0
        if normalized_title:
            title_terms = [term for term in normalized_title.split() if len(term) > 2]
            score += 5 * sum(term in f"{meta} {url_meta}" for term in title_terms)
        if any(term in f"{meta} {url_meta}" for term in ("poster", "movie", "film", "banner", "cover")):
            score += 3
        if node.name in {"img", "picture", "source"}:
            score += 1
        scored.append((score, url))
    if not scored:
        return None
    # Prefer title-matched poster metadata; retain first card image as fallback.
    scored.sort(key=lambda item: item[0], reverse=True)
    return scored[0][1]


def _poster_from_details(details_url: str, title: str) -> str | None:
    """Fallback to the official movie detail page when the listing card is lazy."""
    parsed = urlparse(details_url)
    if parsed.netloc and not parsed.netloc.endswith("blockbusterbd.com"):
        return None
    if details_url.rstrip("/") == NOW_SHOWING_URL.rstrip("/"):
        return None
    try:
        soup = fetch_page(details_url)
    except requests.RequestException:
        return None

    for selector in (
        'meta[property="og:image"]', 'meta[name="twitter:image"]',
        'meta[property="twitter:image"]',
    ):
        meta = soup.select_one(selector)
        if meta and meta.get("content"):
            return _absolute(str(meta.get("content")), details_url)

    # Look for poster-like images first, then any image whose metadata matches.
    for selector in (".movie-poster img", ".poster img", ".movie-detail img", "main img", "article img"):
        image = soup.select_one(selector)
        if image:
            found = _image_from(image, title)
            if found:
                return _absolute(found, details_url)
    return _image_from(soup.body, title) if soup.body else None


def _movie_id(url: str | None, fallback: str) -> str:
    if url:
        match = MOVIE_ID_RE.search(url) or OLD_MOVIE_ID_RE.search(url)
        if match:
            return match.group(1)
    return re.sub(r"[^a-z0-9]+", "-", fallback.casefold()).strip("-") or "unknown"


def _closest_card(anchor: Tag) -> Tag:
    for parent in anchor.parents:
        if not isinstance(parent, Tag) or parent.name in {"body", "html"}:
            break
        text = parent.get_text(" ", strip=True)
        if len(text) > 1800:
            continue
        if parent.find(["h1", "h2", "h3", "h4", "h5", "h6"]):
            return parent
        classes = " ".join(parent.get("class", []))
        if any(token in classes.casefold() for token in ("movie", "card", "film", "item")) and len(text) > 8:
            return parent
    return anchor.parent if isinstance(anchor.parent, Tag) else anchor


def _label_value(text: str, label: str) -> str | None:
    labels = r"CAST|GENRE|DIRECTOR|RUNTIME|RELEASE DATE|FORMAT|RATING|PRICE|MORE"
    match = re.search(rf"\b{re.escape(label)}\s*:?\s*(.*?)(?=\b(?:{labels})\s*:?|$)", text, re.IGNORECASE)
    if not match:
        return None
    value = re.sub(r"\s+", " ", match.group(1)).strip(" :•|-")
    return value or None


def _parse_new_movie_card(anchor: Tag) -> dict | None:
    href = anchor.get("href")
    if not href:
        return None
    details_url = _absolute(str(href))
    if not details_url:
        return None
    card = _closest_card(anchor)
    heading = card.find(["h1", "h2", "h3", "h4", "h5", "h6"])
    raw_title = heading.get_text(" ", strip=True) if heading else card.get_text(" ", strip=True)
    raw_title = re.sub(r"\s+", " ", raw_title).strip()
    if not raw_title or raw_title.casefold() == "more":
        return None
    format_match = re.search(r"\[\s*(2D|3D)\s*\]", raw_title, re.IGNORECASE)
    movie_format = format_match.group(1).upper() if format_match else None
    title = re.sub(r"\s*\[\s*(?:2D|3D)\s*\]\s*", "", raw_title, flags=re.IGNORECASE).strip()
    text = re.sub(r"\s+", " ", card.get_text(" ", strip=True))
    # If the card title was not exposed as a heading, recover it from the
    # detail URL slug rather than returning the entire card text as a title.
    if len(title) > 130:
        slug = urlparse(details_url).path.rstrip("/").split("/")[-1]
        title = re.sub(r"[-_]+", " ", slug).strip().title()
    price_match = re.search(r"(?:৳|Tk\.?\s*)([\d,]+(?:\.\d{1,2})?)", text, re.IGNORECASE)
    return {
        "movie_id": _movie_id(details_url, title),
        "title": title,
        "format": movie_format or "Not specified",
        "rating": _label_value(text, "RATING"),
        "genre": _label_value(text, "GENRE") or "Not specified",
        "cast": _label_value(text, "CAST") or "Not listed",
        "price": price_match.group(0) if price_match else None,
        "poster_url": _image_from(card, title),
        "details_url": details_url,
    }


def _parse_old_movie_cards(soup: BeautifulSoup) -> list[dict]:
    movies = []
    for card in soup.select("article.card, .movie-card, .movie-item"):
        poster = card.select_one("a.poster, a[href*='/Movies/Details/'], a[href*='/movie-details/']")
        if poster is None:
            continue
        href = poster.get("href")
        title = None
        for selector in (".pt", ".movie-title", "h2", "h3", "h4", "h5"):
            node = card.select_one(selector)
            if node and node.get_text(" ", strip=True):
                title = node.get_text(" ", strip=True)
                break
        if not title:
            title = poster.get("aria-label") or poster.get_text(" ", strip=True)
        if not title:
            continue
        text = card.get_text(" ", strip=True)
        format_match = re.search(r"\b(2D|3D)\b", text, re.IGNORECASE)
        price_match = re.search(r"(?:৳|Tk\.?\s*)([\d,]+(?:\.\d{1,2})?)", text, re.IGNORECASE)
        movies.append({
            "movie_id": _movie_id(str(href) if href else None, title),
            "title": title,
            "format": format_match.group(1).upper() if format_match else "Not specified",
            "rating": None,
            "genre": _label_value(text, "GENRE") or "Not specified",
            "cast": _label_value(text, "CAST") or "Not listed",
            "price": price_match.group(0) if price_match else None,
            "poster_url": _image_from(card, title),
            "details_url": _absolute(str(href)) or NOW_SHOWING_URL,
        })
    return movies


def _parse_homepage_movie_cards(soup: BeautifulSoup) -> list[dict]:
    """Parse actual movie-listing links, never generic page sections.

    Blockbuster's homepage also contains a Club Royalé membership section with
    an annual ৳50,000 fee. A broad ancestor search can accidentally associate
    that price and heading with a movie. To prevent this, this parser only
    accepts compact listing anchors that themselves contain a movie title,
    a ticket price, and a booking label. It never reads a price from a page-wide
    or section-wide ancestor.
    """
    movies: list[dict] = []
    seen: set[tuple[str, str]] = set()
    price_re = re.compile(r"(?:from\s*)?(?:৳|Tk\.?\s*)([\d,]{2,9})", re.IGNORECASE)
    format_re = re.compile(r"\b(2D|3D)\b", re.IGNORECASE)
    rating_re = re.compile(r"\b(PG-13|PG|G|R|NC-17|NOT\s+RATED)\b", re.IGNORECASE)

    for anchor in soup.find_all("a", href=True):
        raw = re.sub(r"\s+", " ", anchor.get_text(" ", strip=True)).strip()
        if not raw or not re.search(r"\b(?:book|buy\s+tickets?)\b", raw, re.IGNORECASE):
            continue
        price_match = price_re.search(raw)
        if not price_match:
            continue
        amount = int(price_match.group(1).replace(",", ""))
        # The public listing currently shows ordinary ticket prices. Reject
        # membership fees and other out-of-range amounts rather than guessing.
        if amount < 50 or amount > 5000:
            continue

        href = str(anchor.get("href", ""))
        if re.search(r"club[-_ ]?royale|membership", href, re.IGNORECASE):
            continue

        before_price = raw[:price_match.start()].strip()
        before_price = re.sub(r"\b(?:book|buy\s+tickets?)\b\s*[:›→>-]*\s*$", "", before_price, flags=re.IGNORECASE).strip()
        fmt = format_re.search(before_price)
        rating = rating_re.search(before_price)
        title = before_price
        if fmt:
            title = title[:fmt.start()] + " " + title[fmt.end():]
        if rating:
            # Re-run against the already format-cleaned title below instead of
            # using stale offsets from the original string.
            title = re.sub(r"\b(PG-13|PG|G|R|NC-17|NOT\s+RATED)\b", "", title, flags=re.IGNORECASE)
        title = re.sub(r"\b(?:2D|3D)\b", "", title, flags=re.IGNORECASE)
        title = re.sub(r"\s+", " ", title).strip(" •|–—-:·")
        if not title or len(title) < 2 or len(title) > 130:
            continue
        if title.casefold() in {"club royale", "welcome to club royalé", "become a member"}:
            continue

        # Look only for a nearby image; never use this container's text to
        # determine the title or price.
        image_url = None
        for parent in anchor.parents:
            if not isinstance(parent, Tag) or parent.name in {"body", "html"}:
                break
            if len(parent.get_text(" ", strip=True)) > 900:
                continue
            image_url = _image_from(parent)
            if image_url:
                break

        details_url = _absolute(href) or NOW_SHOWING_URL
        if not image_url:
            image_url = _poster_from_details(details_url, title)
        movie_id = _movie_id(details_url, title)
        movie_format = fmt.group(1).upper() if fmt else "Not specified"
        key = (title.casefold(), movie_format)
        if key in seen:
            continue
        seen.add(key)
        movies.append({
            "movie_id": movie_id,
            "title": title,
            "format": movie_format,
            "rating": rating.group(1) if rating else None,
            "genre": None,
            "cast": None,
            "price": f"from ৳{amount}",
            "poster_url": image_url,
            "details_url": details_url,
        })

    return movies


def get_now_showing_movies() -> list[dict]:
    """Read current movie cards and their published starting ticket prices."""
    soup = fetch_page(NOW_SHOWING_URL)
    # Use the explicit movie listing first. If the live markup changes, return
    # no listings rather than guessing from unrelated page content (for
    # example, the Club Royalé ৳50,000 annual membership section).
    movies = _parse_homepage_movie_cards(soup)
    if movies:
        return movies

    # Legacy markup is accepted only when it has an explicit movie-card class.
    legacy = _parse_old_movie_cards(soup)
    return [movie for movie in legacy if movie.get("title") and len(movie["title"]) <= 130]


def _schedule_card(anchor: Tag) -> Tag:
    for parent in anchor.parents:
        if not isinstance(parent, Tag) or parent.name in {"body", "html"}:
            break
        text = parent.get_text(" ", strip=True)
        if len(text) > 2200:
            continue
        if parent.find(["h1", "h2", "h3", "h4", "h5", "h6"]):
            return parent
        classes = " ".join(parent.get("class", []))
        if any(token in classes.casefold() for token in ("show", "schedule", "movie", "hall", "screen")) and len(text) > 10:
            return parent
    return anchor.parent if isinstance(anchor.parent, Tag) else anchor


def _parse_old_schedule(soup: BeautifulSoup, target_date: str) -> list[dict]:
    schedules = []
    for card in soup.select(".show-media"):
        title_element = card.select_one(".show-title")
        if not title_element:
            continue
        detail_path = title_element.get("href")
        title = title_element.get_text(" ", strip=True)
        halls = []
        for hall_row in card.select(".th-row"):
            hall_name = hall_row.select_one(".th")
            times = []
            for time_element in hall_row.select(".time"):
                times.append({
                    "time": time_element.get_text(" ", strip=True),
                    "booking_url": _absolute(time_element.get("href")) or SCHEDULE_URL,
                })
            halls.append({"hall": hall_name.get_text(" ", strip=True) if hall_name else "Blockbuster Cinemas", "showtimes": times})
        schedules.append({
            "movie_id": _movie_id(str(detail_path) if detail_path else None, title),
            "title": title,
            "format_and_genre": card.select_one(".sch-meta").get_text(" ", strip=True) if card.select_one(".sch-meta") else "",
            "poster_url": _image_from(card, title),
            "halls": halls,
            "date": target_date,
        })
    return schedules


def get_movie_schedule(target_date: str) -> list[dict]:
    """Read showtimes for a date, accepting linked and non-linked time nodes."""
    soup = fetch_page(f"{SCHEDULE_URL}?date={target_date}")
    old = _parse_old_schedule(soup, target_date)
    if old:
        return old

    grouped: dict[tuple[str, str], dict] = {}
    seen_times: set[tuple[str, str, str, str]] = set()
    # The current schedule markup may render showtimes as buttons/spans rather
    # than anchors, so inspect visible time-bearing elements as well.
    time_nodes = []
    for node in soup.find_all(["a", "button", "span", "div", "time"]):
        time_text = node.get_text(" ", strip=True)
        if TIME_RE.fullmatch(time_text):
            time_nodes.append(node)

    for node in time_nodes:
        time_text = node.get_text(" ", strip=True)
        card = _schedule_card(node)
        heading = card.find(["h1", "h2", "h3", "h4", "h5", "h6"])
        title = heading.get_text(" ", strip=True) if heading else ""
        if not title:
            detail_anchor = card.select_one("a[href*='/movie-details/'], a[href*='/Movies/Details/']")
            if detail_anchor:
                slug = urlparse(str(detail_anchor.get("href"))).path.rstrip("/").split("/")[-1]
                title = re.sub(r"[-_]+", " ", slug).title()
        if not title:
            continue

        card_text = card.get_text(" ", strip=True)
        format_match = re.search(r"\b(2D|3D)\b", card_text, re.IGNORECASE)
        format_text = format_match.group(1).upper() if format_match else ""
        detail_anchor = card.select_one("a[href*='/movie-details/'], a[href*='/Movies/Details/']")
        movie_id = _movie_id(str(detail_anchor.get("href")), title) if detail_anchor else _movie_id(None, title)
        key = (movie_id, title.casefold())

        hall_name = "Blockbuster Cinemas"
        for parent in node.parents:
            if not isinstance(parent, Tag) or parent is card:
                break
            classes = " ".join(parent.get("class", [])).casefold()
            candidate = parent.get_text(" ", strip=True)
            if any(token in classes for token in ("hall", "screen", "auditorium")) and len(candidate) < 180:
                hall_name = candidate
                break
        if hall_name == "Blockbuster Cinemas":
            hall_match = re.search(r"\b(CLUB\s*ROYALE|UTSHOB|EXPOSURE|MONTAGE|IRIS)\b", card_text, re.IGNORECASE)
            if hall_match:
                hall_name = hall_match.group(1).title()

        if key not in grouped:
            grouped[key] = {
                "movie_id": movie_id,
                "title": title,
                "format_and_genre": format_text,
                "poster_url": _image_from(card, title),
                "halls": [],
                "date": target_date,
            }
        booking_url = _absolute(str(node.get("href"))) if node.name == "a" and node.get("href") else SCHEDULE_URL
        dedupe_key = (movie_id, hall_name, time_text, booking_url)
        if dedupe_key in seen_times:
            continue
        seen_times.add(dedupe_key)
        halls = grouped[key]["halls"]
        hall = next((item for item in halls if item["hall"] == hall_name), None)
        if hall is None:
            hall = {"hall": hall_name, "showtimes": []}
            halls.append(hall)
        hall["showtimes"].append({"time": time_text, "booking_url": booking_url})

    return list(grouped.values())

