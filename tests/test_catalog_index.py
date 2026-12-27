"""The index may return extra candidates. It must never hide a code or size match."""
from pathlib import Path
import sys, unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import receiver


class IndexTests(unittest.TestCase):
    def setUp(self):
        root = Path("/synthetic")
        p = patch.object(receiver, "root", root, create=True)
        p.start()
        self.addCleanup(p.stop)
        self.root = root

    def test_renamed_and_adjacent_sizes(self):
        catalog = receiver.Catalog([(self.root / f"anonymous-{i}.mp4", i) for i in range(100,200)])
        self.assertEqual({x[1] for x in catalog.candidates(["IPX", "654"],123)}, {122,123,124})

    def test_code_matches_and_incremental_updates(self):
        catalog = receiver.Catalog([])
        for n, (code,name) in enumerate([
            ("FC2-45678","FC2-PPV-45678/a.mp4"),
            ("HEYZO-0031","HEYZO-00031/b.mp4"),
            ("091825_100","091825100.mp4"),
            ("n1243","Tokyo-Hot/n1243/a.wmv"),
            ("MD-0010-2","MD00102.mp4"),
            ("91CM-166","91cm166-x.mp4"),
        ]):
            catalog.append((self.root / name, 1000+n))
            with patch.object(receiver, "videos", catalog, create=True):
                result = receiver.compare(dict(code=code,target="other",size=30000000))
                self.assertEqual(result["status"],"conflict",code)

    def test_bucket_is_not_movie(self):
        catalog = receiver.Catalog([(self.root/"HEYZO-1001-/HEYZO-1789/video.mp4",234)])
        with patch.object(receiver, "videos",catalog,create=True):
            self.assertEqual(receiver.compare(dict(code="HEYZO-1001",target="other",size=456))["status"],"new")

    def test_fc2_search_aliases_keep_numeric_boundaries(self):
        for code in ("FC2-123456", "FC2-PPV-123456", "fc2ppv123456"):
            for path in ("FC2-123456/a.mp4", "FC2-PPV-123456/a.mp4", "fc2ppv123456.mp4",
                         "FC2123456/a.mp4", "FC2/123456/a.mp4", "fc2_ppv_123456.mp4"):
                catalog = receiver.Catalog([(self.root / path, 100)])
                with patch.object(receiver, "videos", catalog, create=True):
                    result = receiver.compare(dict(code=code, target="other", size=2000))
                    self.assertEqual(result["status"], "conflict", (code, path))
            others = ["FC2-PPV-1234567/a.mp4", "FC2-9123456/a.mp4", "SONE-123456.mp4"]
            catalog = receiver.Catalog([(self.root / path, 100) for path in others])
            with patch.object(receiver, "videos", catalog, create=True):
                self.assertEqual(receiver.compare(dict(code=code, target="other", size=2000))["status"], "new")
