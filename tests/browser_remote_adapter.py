"""Run the unchanged browser assertions using an already connected, isolated Page.

Example in a remote Python browser session::

    from browser_remote_adapter import run_checks
    await run_checks("react_ui_qa.py", page)

The repository's generated synthetic fixtures and test dependencies must exist
at their usual relative paths. This adapter changes browser startup and the
asyncio entry point only. Patchright evaluation is set to Playwright's main-world
semantics for the run. It never closes the supplied browser or its original page.
"""

from contextlib import contextmanager
from functools import wraps
import inspect
from pathlib import Path
import sys
from types import SimpleNamespace

TESTS = Path(__file__).resolve().parent


@contextmanager
def _main_world_evaluation(page):
    replacements = []
    for target in [type(page), type(page.locator("body"))]:
        original = target.evaluate
        if "isolated_context" not in inspect.signature(original).parameters:
            continue

        def adapt(method):
            @wraps(method)
            async def evaluate(self, *args, **options):
                options["isolated_context"] = False
                return await method(self, *args, **options)
            return evaluate

        replacements.append((target, original))
        target.evaluate = adapt(original)
    try:
        yield
    finally:
        for target, original in replacements:
            target.evaluate = original


class _RemoteBrowser:
    def __init__(self, original):
        self.original = original
        self.pages = []

    @property
    def version(self):
        return self.original.version

    async def new_page(self, **options):
        page = await self.original.new_page(**options)
        self.pages.append(page)
        return page

    async def close(self):
        for page in self.pages:
            if not page.is_closed():
                await page.close()


class _RemotePlaywright:
    def __init__(self, browser):
        self.browser = browser

    async def __aenter__(self):
        async def launch(**options):
            if set(options) - {"args", "executable_path"}:
                raise ValueError("The remote adapter only replaces the executable and process launch arguments.")
            return self.browser
        return SimpleNamespace(chromium=SimpleNamespace(launch=launch))

    async def __aexit__(self, *args):
        return False


async def run_checks(script_name: str, page):
    """Execute one browser script without changing its assertions or fixtures."""
    if Path(script_name).name != script_name or not script_name.endswith(".py"):
        raise ValueError("Choose a Python test file in the tests directory.")
    path = TESTS / script_name
    source = path.read_text()
    playwright_import = "from playwright.async_api import async_playwright"
    entry_point = "asyncio.run(main())"
    if source.count(playwright_import) != 1 or not source.rstrip().endswith(entry_point):
        raise ValueError("Unexpected browser-test entry point; adapt it explicitly before running.")
    source = source.replace(playwright_import, "", 1)
    source = source.rstrip()[:-len(entry_point)]
    browser = _RemoteBrowser(page.context.browser)
    namespace = {
        "__file__": str(path), "__name__": "__main__",
        "async_playwright": lambda: _RemotePlaywright(browser),
    }
    old_path = sys.path[:]
    sys.path.insert(0, str(TESTS))
    try:
        with _main_world_evaluation(page):
            exec(compile(source, str(path), "exec"), namespace)
            await namespace["main"]()
    finally:
        sys.path[:] = old_path
        await browser.close()
