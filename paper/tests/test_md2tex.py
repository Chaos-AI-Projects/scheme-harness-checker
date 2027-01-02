"""Tests for md2tex.py, which turns preprint.md into preprint.tex.

The tests that compile need `tectonic` and `pdftotext` on PATH, and skip without them.
"""
import re
import shutil
import subprocess
import sys
from collections import Counter
from pathlib import Path

import pytest

PAPER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(PAPER))

import md2tex  # noqa: E402

LAYOUT = {"paper": {"author": "An Author", "email": "a_b@example.org", "date": "1 May 2020"},
          "table": []}


def body(markdown, layout=LAYOUT):
    """The converted document between the title block and the end."""
    tex = md2tex.convert("# T\n\n" + markdown, layout)
    return tex.split("\\maketitle\n", 1)[1].rsplit("\\end{document}", 1)[0].strip()


def flat(markdown, layout=LAYOUT):
    return " ".join(body(markdown, layout).split())


# --- text -------------------------------------------------------------------------------------

@pytest.mark.parametrize("raw, tex", [
    ("cost at $4 and $20 per", r"cost at \$4 and \$20 per"),
    ("37.9% of A & B, a_b #1 {x}", r"37.9\% of A \& B, a\_b \#1 \{x\}"),
    ("takes 3^n calls", r"takes $3^{n}$ calls"),
    ("p <0.001 at gated@3", r"p <0.001 at gated@3"),
    ("a gap of -2.1 to +3.1", r"a gap of $-$2.1 to +3.1"),
    ("an interval of [-6.8, -0.6]", r"an interval of [$-$6.8,~$-$0.6]"),
    ("[1.7%, 8.0%], [a, 2]", r"[1.7\%,~8.0\%], [a, 2]"),
    ("turn-0 on 2026-12-29", r"turn-0 on \mbox{2026-12-29}"),
    ("so qwen3.5-27b's 101", r"so \mbox{qwen3.5-27b}'s 101"),
    ('called "trying again", or ("so")', r"called ``trying again'', or (``so'')"),
    ("p = 0.031 or p < 0.05", r"p~=~0.031 or p~<~0.05"),
    ("took 0.37 s and 8 GB, 3 sets", r"took 0.37~s and 8~GB, 3 sets"),
    ("see Section 4.6 and Appendix A", r"see Section~4.6 and Appendix~A"),
    ("in Sections 4.2 to 4.5", r"in Sections~4.2 to 4.5"),
    ("qwen3.5 † and ‡", r"qwen3.5 \textdagger{} and \textdaggerdbl{}"),
    ("λ, è, ü, ć", r"$\lambda$, \`{e}, \"{u}, \'{c}"),
    ("Nguyễn", r"Nguy{\fontencoding{T5}\selectfont\~{\ecircumflex}}n"),
    ("**Bold.** and *italic*", r"\textbf{Bold.} and \emph{italic}"),
])
def test_prose(raw, tex):
    assert flat(raw) == tex


def test_a_section_reference_split_over_two_lines_is_still_tied():
    assert flat("see Section\n4.6 now") == "see Section~4.6 now"


def test_a_character_the_table_does_not_know_is_an_error():
    with pytest.raises(ValueError, match="U\\+4E2D"):
        body("中")


def test_markup_the_converter_does_not_know_is_an_error():
    with pytest.raises(ValueError, match="blockquote_open"):
        body("> quoted")
    with pytest.raises(ValueError, match="link_open"):
        body("[text](https://example.org)")


@pytest.mark.parametrize("raw, tex", [
    ("`(- n 1)`", r"\texttt{(-~n~1)}"),
    ("`(vector-set! v 0 x)`", r"\texttt{(vector-\codebreak{}set! v 0 x)}"),
    ("`3^n #f ~a $primitive a%b`",
     r"\texttt{3\textasciicircum{}n \#f \textasciitilde{}a \$primitive a\%b}"),
    (r"`a\b{}`", r"\texttt{a\textbackslash{}b\{\}}"),
    ("`'()`", r"\texttt{\textquotesingle{}()}"),
    ('`"name"`', r'\texttt{\textquotedbl{}name\textquotedbl{}}'),
    ("`--x <<`", r"\texttt{-{}-x~<{}<}"),
    ("`(vector a b)`", r"\texttt{(vector~a~b)}"),
    ("`(vector a bc)`", r"\texttt{(vector a bc)}"),
    ("`exact->inexact`", r"\texttt{exact->\codebreak{}inexact}"),
    ("`send_money`", r"\texttt{send\_\codebreak{}money}"),
    ("`k-1`", r"\texttt{k-1}"),
])
def test_inline_code(raw, tex):
    assert flat(raw) == tex


def test_a_word_longer_than_a_line_of_the_file_stays_whole():
    url = "https://example.org/" + "a" * 100
    assert body(f"at {url} now") == f"at\n\\url{{{url}}}\nnow"


def test_code_block_is_verbatim():
    assert body("```scheme\n(if (= n 0) '() \"$_%\")\n```") == (
        "\\begin{codeblock}\n\\begin{verbatim}\n(if (= n 0) '() \"$_%\")\n"
        "\\end{verbatim}\n\\end{codeblock}")


def test_links():
    assert flat("at https://a.org/b_c/d-e.html.") == r"at \url{https://a.org/b_c/d-e.html}."
    assert flat("doi:10.1007/978-3_1.") == (
        r"\href{https://doi.org/10.1007/978-3_1}{doi:\nolinkurl{10.1007/978-3_1}}.")
    assert flat("arXiv:2503.18813v2.") == (
        r"\href{https://arxiv.org/abs/2503.18813v2}{arXiv:2503.18813v2}.")


# --- structure --------------------------------------------------------------------------------

def test_title_block_holds_the_author_in_one_macro():
    tex = md2tex.convert("# A 100% Title\n\ntext", LAYOUT)
    assert tex.count("An Author") == 1
    assert "\\newcommand{\\paperauthor}{An Author}\n" in tex
    assert ("\\title{A 100\\% Title}\n"
            "\\author{\\paperauthor\\\\"
            "\\href{mailto:a_b@example.org}{\\nolinkurl{a_b@example.org}}}\n"
            "\\date{1 May 2020}\n") in tex


def test_a_layout_may_bring_its_own_preamble():
    tex = md2tex.convert("# A 100% Title\n\ntext", {"paper": {"series": "V"}, "table": []},
                         "\\title{@TITLE@}\n\\date{@SERIES@}\n\\maketitle\n")
    assert tex == ("\\title{A 100\\% Title}\n\\date{V}\n\\maketitle\n\ntext\n\n"
                   "\\end{document}\n")


def test_a_value_the_preamble_asks_for_must_be_in_the_layout():
    with pytest.raises(KeyError, match="email"):
        md2tex.convert("# T\n\ntext", {"paper": {"author": "A", "date": "D"}, "table": []})


def test_only_the_headings_the_layout_names_may_go_without_a_number():
    layout = {"paper": LAYOUT["paper"] | {"unnumbered": ["Data & code"]}, "table": []}
    assert body("## 1. A\n\n## Data & code\n\n## 2. B", layout).split("\n\n") == [
        "\\section{A}", "\\section*{Data \\& code}", "\\section{B}"]
    with pytest.raises(ValueError, match="without a number"):
        body("## Other", layout)
    with pytest.raises(ValueError, match="without a number"):
        body("### Data & code", layout)


def test_abstract_is_an_environment():
    assert body("## Abstract\n\nShort.\n\n## 1. One\n\nText.") == (
        "\\begin{abstract}\nShort.\n\\end{abstract}\n\n\\section{One}\n\nText.")


def test_a_document_may_end_with_its_abstract():
    assert body("## Abstract\n\nShort.") == "\\begin{abstract}\nShort.\n\\end{abstract}"


def test_a_subsection_before_any_section_is_numbered_from_zero():
    assert body("### 0.1 A") == "\\subsection{A}"


def test_headings_and_appendices():
    text = ("## 1. A\n\n### 1.1 B\n\n### 1.2 C\n\n## 2. D\n\n### 2.1 E\n\n"
            "## Appendix A. F\n\n## Appendix B. G")
    assert body(text).split("\n\n") == [
        "\\section{A}", "\\subsection{B}", "\\subsection{C}", "\\section{D}", "\\subsection{E}",
        "\\appendix\n\\section{F}", "\\section{G}"]


@pytest.mark.parametrize("text", [
    "## 2. A", "## 1. A\n\n## 3. B", "## 1. A\n\n### 1.2 B", "## Appendix B. A",
    "## 1. A\n\n### 1.1 B\n\n## 2. C\n\n### 2.2 D", "## Unnumbered"])
def test_a_heading_latex_would_number_otherwise_is_an_error(text):
    with pytest.raises(ValueError, match="heading"):
        body(text)


def test_lists():
    assert body("- a\n  b\n- c") == "\\begin{itemize}\n\\item a b\n\\item c\n\\end{itemize}"
    assert body("1. a\n2. b") == "\\begin{enumerate}\n\\item a\n\\item b\n\\end{enumerate}"
    assert "\\item {}[x]" in body("- [x] a")


def test_references():
    text = ("## References\n\n- Lee, C. (2001). *POPL 2001*, 81-92. Accessed 2026-12-28.\n"
            "- Wood, G. (n.d.). X.")
    assert body(text) == (
        "\\begin{thebibliography}{}\n"
        "\\bibitem{ref1} Lee, C. (2001). \\emph{POPL 2001}, 81--92. Accessed \\mbox{2026-12-28}.\n"
        "\\bibitem{ref2} Wood, G. (n.d.). X.\n"
        "\\end{thebibliography}")


def test_figure():
    text = "![Five, panels](figures/c.png)\n\n**Figure 1.** Tasks of `x`."
    assert body(text) == (
        "\\begin{figure}[htbp]\n\\centering\n"
        "\\includegraphics[width=\\linewidth,alt={Five, panels}]{figures/c.png}\n"
        "\\caption{Tasks of \\texttt{x}.}\n\\end{figure}")


def test_a_figure_without_its_numbered_caption_is_an_error():
    for caption in ("**Figure 2.** Text.", "Text."):
        with pytest.raises(ValueError, match="Figure 1"):
            body(f"![a](f.png)\n\n{caption}")


# --- tables -----------------------------------------------------------------------------------

TABLE = """\
| model | gap (pp) | note | 95% CI |
| --- | --- | --- | --- |
| a_1 | -60.9 | x | [-1.0, +2.0] |
| b | +3.1 | | <0.001 |
"""


def test_table_aligns_numbers_right_and_escapes_cells():
    assert body(TABLE) == (
        "\\begin{papertable}\\small\n"
        "\\begin{tabular}{@{}lrlr@{}}\n\\toprule\n"
        "model & gap (pp) & note & 95\\% CI \\\\\n\\midrule\n"
        "a\\_1 & $-$60.9 & x & [$-$1.0,~+2.0] \\\\\n"
        "b & +3.1 &  & <0.001 \\\\\n"
        "\\bottomrule\n\\end{tabular}\n\\end{papertable}")


def test_a_thirteen_column_table():
    header = "| model | ungated | " + " | ".join(str(k) for k in range(11)) + " |"
    row = "| m | " + " | ".join(str(100 + k) for k in range(12)) + " |"
    tex = body("\n".join([header, "|" + " --- |" * 13, row]))
    assert "{@{}l" + "r" * 12 + "@{}}" in tex
    assert "m & " + " & ".join(str(100 + k) for k in range(12)) + " \\\\" in tex


def test_a_wrapped_header_is_aligned_like_its_column():
    tex = body("| the model | mean (pp) |\n| --- | --- |\n| a | 1 |")
    assert "\n\\head{l}{the\\\\model} & \\head{r}{mean\\\\(pp)} \\\\\n" in tex


def test_table_layout_comes_from_the_sidecar():
    layout = {"paper": LAYOUT["paper"], "table": [
        {"header": "model | gap (pp) | note | 95% CI", "size": "footnotesize", "colsep": 3,
         "widths": [0, 0, 0.4, 0]}]}
    tex = body(TABLE, layout)
    assert tex.startswith("\\begin{papertable}\\footnotesize\\setlength{\\tabcolsep}{3pt}\n")
    assert "{@{}lrP{0.4\\linewidth}r@{}}" in tex
    assert "+2.0] \\\\\n\\addlinespace\nb & " in tex, "rows that wrap are set apart"
    assert "<0.001 \\\\\n\\bottomrule" in tex


def test_long_table_repeats_its_header():
    layout = {"paper": LAYOUT["paper"], "table": [
        {"header": "model | gap (pp) | note | 95% CI", "long": True}]}
    tex = body(TABLE, layout)
    assert tex.startswith("{\\small\n\\begin{longtable}{@{}lrlr@{}}\n\\toprule\n")
    assert "\\midrule\n\\endhead\n\\bottomrule\n\\endfoot\na\\_1 &" in tex
    assert tex.endswith("<0.001 \\\\\n\\end{longtable}}")


def test_a_layout_entry_that_matches_no_table_is_an_error():
    layout = {"paper": LAYOUT["paper"], "table": [{"header": "gone | away"}]}
    with pytest.raises(ValueError, match="gone | away"):
        body(TABLE, layout)


def test_a_layout_entry_needs_a_width_for_every_column():
    layout = {"paper": LAYOUT["paper"], "table": [
        {"header": "model | gap (pp) | note | 95% CI", "widths": [0, 0.4]}]}
    with pytest.raises(ValueError, match="zip"):
        body(TABLE, layout)


def test_a_row_that_starts_with_a_bracket_is_not_an_argument_of_the_line_break():
    assert "\\midrule\n{}[1,~2] & 3 \\\\" in body("| a | b |\n| --- | --- |\n| [1, 2] | 3 |")


@pytest.mark.parametrize("text, width, lines", [
    ("gap", 2, "gap"),
    ("gap to ungated, C3 (pp)", 8, "gap to\\\\ungated,\\\\C3 (pp)"),
    ("model error", 1, "model\\\\error"),
    ("one two", 7, "one two"),
    ("gap (pp)", 2, "gap (pp)"),
    ("mean (pp)", 2, "mean\\\\(pp)"),
    ("ab turn-zero", 1, "ab\\\\turn-zero"),
    ("one long name", 9, "one long\\\\name"),
])
def test_header_wrapping(text, width, lines):
    assert "\\\\".join(md2tex.wrap_header(text, width)) == lines


# --- the paper itself -------------------------------------------------------------------------

def test_the_committed_tex_is_what_the_script_generates():
    assert (PAPER / "preprint.tex").read_text() == md2tex.convert(
        (PAPER / "preprint.md").read_text(), md2tex.read_layout())


def test_the_paper_names_its_author_contact_address_and_a_fixed_date():
    tex = (PAPER / "preprint.tex").read_text()
    assert "\\newcommand{\\paperauthor}{Jun Sheng}\n" in tex
    assert "\\nolinkurl{jsheng2au@gmail.com}" in tex
    assert "\\date{30 December 2026, corrected 2 January 2027}\n" in tex


def test_the_generated_tex_is_ascii_with_balanced_quotes():
    tex = (PAPER / "preprint.tex").read_text()
    assert tex.isascii()
    prose = re.sub(r"\\begin\{verbatim\}.*?\\end\{verbatim\}", "", tex, flags=re.S)
    assert prose.count("``") == prose.count("''") > 0


def markdown_words(text):
    text = text.split("\n", 1)[1]  # the title
    for pattern in (r"^## (?:Abstract|References)$", r"^#+ (?:Appendix [A-Z]\.|[\d.]+) ",
                    r"^!\[.*\)$", r"^\*\*Figure 1\.\*\*", r"^[1-9]\. ", r"^```\w*$"):
        text = re.sub(pattern, "", text, flags=re.M)
    return re.findall(r"\w+", text)


def tex_words(text):
    text = text.split("\\maketitle", 1)[1]
    text = text.replace(r"{\fontencoding{T5}\selectfont\~{\ecircumflex}}", "\u1ec5")
    for command, char in {r"\`{e}": "\u00e8", r'\"{u}': "\u00fc", r"\'{c}": "\u0107",
                          r"$\lambda$": "\u03bb", r"\codebreak{}": "", r"\_": "_",
                          r"\\": " "}.items():
        text = text.replace(command, char)
    for pattern in (r"\\begin\{(?:tabular|longtable)\}\{.*\}$",
                    r"\\(?:begin|end)\{\w+\}(?:\[\w+\])?", r"\\includegraphics.*",
                    r"\\bibitem\{\w+\}", r"\\href\{[^}]*\}", r"\\head\{.\}",
                    r"\\setlength\{\\tabcolsep\}\{\w+\}", r"\\[a-zA-Z]+"):
        text = re.sub(pattern, " ", text, flags=re.M)
    return re.findall(r"\w+", text)


def test_every_word_of_the_markdown_is_in_the_tex_in_order():
    words = markdown_words((PAPER / "preprint.md").read_text())
    assert len(words) > 10000
    assert tex_words((PAPER / "preprint.tex").read_text()) == words


def test_the_script_writes_the_tex_beside_the_markdown(tmp_path):
    for name in ("md2tex.py", "preprint.md", "layout.toml"):
        shutil.copy(PAPER / name, tmp_path)
    subprocess.run([sys.executable, str(tmp_path / "md2tex.py")], check=True, cwd="/")
    assert (tmp_path / "preprint.tex").read_text() == (PAPER / "preprint.tex").read_text()


def test_the_script_converts_the_paper_of_another_layout(tmp_path):
    (tmp_path / "other.toml").write_text(
        'table = []\n[paper]\nsource = "note.md"\npreamble = "head.tex"\n')
    (tmp_path / "head.tex").write_text("\\title{@TITLE@}\n")
    (tmp_path / "note.md").write_text("# T\n\ntext")
    subprocess.run([sys.executable, str(PAPER / "md2tex.py"), "other.toml"], check=True,
                   cwd=tmp_path)
    assert (tmp_path / "note.tex").read_text() == "\\title{T}\n\ntext\n\n\\end{document}\n"


@pytest.fixture(scope="module")
def compiled(tmp_path_factory):
    if not (shutil.which("tectonic") and shutil.which("pdftotext")):
        pytest.skip("needs tectonic and pdftotext")
    out = tmp_path_factory.mktemp("tex")
    run = subprocess.run(["tectonic", "--keep-logs", "--outdir", str(out), "preprint.tex"],
                         cwd=PAPER, capture_output=True, text=True, timeout=900)
    assert run.returncode == 0, run.stderr[-3000:]
    return out


def test_no_box_is_overfull_by_more_than_5pt(compiled):
    log = (compiled / "preprint.log").read_text(errors="replace")
    wide = [line for line in log.splitlines()
            if (m := re.match(r"Overfull \\hbox \(([\d.]+)pt", line)) and float(m[1]) > 5]
    assert wide == []
    assert "Missing character" not in log


def pdf_text(directory, *options):
    """The text of the letter-size pages, cropped above the page numbers."""
    crop = ["-x", "0", "-y", "0", "-W", "612", "-H", "730"]
    return plain(subprocess.run(
        ["pdftotext", *crop, *options, str(directory / "preprint.pdf"), "-"],
        capture_output=True, text=True, check=True).stdout)


def plain(text):
    return text.replace("\u2212", "-").replace("\u2013", "-")


NUMBER = r"(?:(?<![\w.)\]])[-+])?\d+(?:,\d{3})*(?:\.\d+)*"


def title_block_and_text(compiled):
    return re.split(r"\n\s*Abstract\n", pdf_text(compiled), maxsplit=1)


def test_the_title_block_of_the_pdf(compiled):
    lines = [line.strip() for line in title_block_and_text(compiled)[0].splitlines()]
    assert [line for line in lines if line][-3:] == [
        "Jun Sheng", "jsheng2au@gmail.com", "30 December 2026, corrected 2 January 2027"]


def test_every_number_in_the_markdown_is_in_the_pdf_equally_often(compiled):
    markdown = (PAPER / "preprint.md").read_text()
    markdown = re.sub(r"!\[.*?\]\(.*?\)", "", markdown)  # the alternative text is not printed
    pdf = title_block_and_text(compiled)[1]
    before, references, after = re.split(r"## References|(?=## Appendix A\.)", markdown)
    pdf_before, pdf_references, pdf_after = re.split(
        r"[\n\f](?:References|A\s+The allowlist)\n", pdf)
    assert Counter(re.findall(NUMBER, before + after)) == \
        Counter(re.findall(NUMBER, pdf_before + "\n" + pdf_after))
    # A DOI may break over a line at a full stop, so compare runs of digits here.
    assert Counter(re.findall(r"\d+", references)) == Counter(re.findall(r"\d+", pdf_references))


def test_every_table_row_keeps_its_numbers_in_order(compiled):
    lines = Counter(tuple(re.findall(NUMBER, line))
                    for line in pdf_text(compiled, "-layout").split("\n"))
    long = {entry["header"] for entry in md2tex.read_layout()["table"]
            if entry.get("long") or entry.get("widths")}
    rows = Counter()
    header = None
    for line in (PAPER / "preprint.md").read_text().split("\n"):
        if not line.startswith("|"):
            header = None
        elif header is None:
            header = line.strip("| ")
        elif not line.startswith("| ---") and header not in long:
            rows[tuple(re.findall(NUMBER, line))] += 1
    assert len(rows) > 100
    assert {row: count for row, count in rows.items() if row and lines[row] < count} == {}
