"""Real Chromium touch gestures on the production UI with synthetic lights only."""

import asyncio
import json
from pathlib import Path

from playwright.async_api import async_playwright
from browser_support import chromium_launch_options

ROOT = Path(__file__).resolve().parents[1]


async def main():
    async with async_playwright() as playwright:
        browser = await playwright.chromium.launch(**chromium_launch_options())
        page = await browser.new_page(
            viewport={"width": 390, "height": 844}, has_touch=True, is_mobile=True,
        )
        await page.set_content((ROOT / "qa/demo.html").read_text())
        await page.wait_for_function("window.DECK_BOOT.ready")
        await page.get_by_role("tab", name="Settings", exact=True).click()
        room_map = page.get_by_role("group", name="Bulb placement and state", exact=True)
        await room_map.scroll_into_view_if_needed()
        await page.evaluate("window.__touchCancelled = 0")
        await room_map.evaluate("el => el.addEventListener('pointercancel', () => window.__touchCancelled++)")
        initial = await page.evaluate("structuredClone(window.HUE_BOARD_INITIAL)")
        light_id = initial["layout"]["order"][0]
        before = initial["layout"]["placements"][light_id]
        marker = room_map.get_by_role("button").first
        box = await marker.bounding_box()
        assert box is not None
        x, y = box["x"] + box["width"] / 2, box["y"] + box["height"] / 2
        cdp = await page.context.new_cdp_session(page)

        async def gesture(x, y, dx, dy):
            await cdp.send("Input.dispatchTouchEvent", {
                "type": "touchStart", "touchPoints": [{"x": x, "y": y, "id": 1}],
            })
            for step in range(1, 13):
                await cdp.send("Input.dispatchTouchEvent", {
                    "type": "touchMove", "touchPoints": [{
                        "x": x + dx * step / 12, "y": y + dy * step / 12, "id": 1,
                    }],
                })
                await page.wait_for_timeout(20)
            await cdp.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})

        await gesture(x, y, 20, 85)
        packet = await page.evaluate("JSON.parse(window.DECK.exchange(window.HUE_BOARD_INITIAL))")
        assert packet["edit"] is not None, "Dragging a fixture must save a position"
        after = packet["edit"]["layout"]["placements"][light_id]
        assert after["y"] - before["y"] > 0.3, "Vertical fixture dragging was interrupted by page scrolling"
        assert await page.evaluate("window.__touchCancelled") == 0, "Fixture drag must retain pointer control"
        assert {key: value for key, value in after.items() if key not in ["x", "y"]} == {
            key: value for key, value in before.items() if key not in ["x", "y"]
        }, "Dragging must preserve phase, trim, ceilings and fixture roles"
        assert packet["command"] is None, "Moving a marker must not issue a light command"

        # Scrolling remains available when a gesture starts on empty map space.
        await room_map.scroll_into_view_if_needed()
        bounds = await room_map.bounding_box()
        assert bounds is not None
        scroll_before = await page.evaluate("scrollY")
        await gesture(bounds["x"] + 5, bounds["y"] + bounds["height"] * 0.8, 0, -70)
        await page.wait_for_function("previous => scrollY > previous + 20", arg=scroll_before)
        packet = await page.evaluate("JSON.parse(window.DECK.exchange(window.HUE_BOARD_INITIAL))")
        assert packet["edit"] is None and packet["command"] is None, "Map scrolling must not edit lights"
        result = {
            "passed": 6,
            "browser": browser.version,
            "method": "Chromium CDP touch gestures, production offline UI, synthetic fixtures",
            "physicalHardware": False,
        }
        (ROOT / "qa/v5/touch-ui-results.json").write_text(json.dumps(result, indent=2))
        print(json.dumps(result, indent=2))
        await browser.close()


asyncio.run(main())
