"""A format change keeps the article's original view."""

import unittest
from io import StringIO

from scripts.reader_counts import combine


def export(*rows):
    return StringIO("date,metric,dimension,visitors,pageviews\n" + "".join(line + "\n" for line in rows))


class ReaderCounts(unittest.TestCase):
    def test_the_shelf_and_switch_do_not_add_views(self):
        paths = export(
            "2026-12-26,pathname,/read/,4,9",
            "2026-12-26,pathname,/posts/a/,2,4",
            "2026-12-26,pathname,/posts/b/,1,1",
            "2026-12-27,pathname,/posts/a/,1,1",
        )
        events = export(
            "2026-12-26,event,Switch /posts/a/,1,2",
            "2026-12-26,event,Return /posts/a/,1,1",
            "2026-12-26,event,Book /posts/a/,2,3",
            "2026-12-26,event,Book /posts/c/,1,2",
            "2026-12-26,event,Outbound Link,2,5",
            "2026-12-26,event,Book /read/?key=private,1,1",
        )
        output = StringIO()
        combine(paths, events, output)
        self.assertEqual(
            output.getvalue().splitlines(),
            [
                "date,path,article_views,chapter_opens,switches,returns,views",
                "2026-12-26,/posts/a/,4,3,2,1,6",
                "2026-12-26,/posts/b/,1,0,0,0,1",
                "2026-12-26,/posts/c/,0,2,0,0,2",
                "2026-12-27,/posts/a/,1,0,0,0,1",
            ],
        )

    def test_incomplete_or_inconsistent_exports_are_not_totals(self):
        hit = "2026-12-26,event,Book /posts/a/,1,1"
        for events in (
            export(hit, hit),
            export("2026-12-26,event,_other,1,8"),
            export("2026-12-26,event,Return /posts/a/,1,1"),
            export("2026-12-26,pathname,/posts/a/,1,1"),
            export("2026-12-26,event,Book /posts/a/,1,-1"),
            StringIO("date,unique_visitors,total_pageviews,bounce_rate\n"),
        ):
            output = StringIO()
            with self.subTest(data=events.getvalue()), self.assertRaises(ValueError):
                combine(export(), events, output)
            self.assertEqual(output.getvalue(), "")
