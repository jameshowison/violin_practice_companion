import 'package:musicxml_tools/musicxml_tools.dart';
import 'package:test/test.dart';

/// Two A4 eighths under one slur, then a B4; [extra] goes before the
/// part-list.
String _score({String extra = '', String accidental = ''}) =>
    '<?xml version="1.0"?><score-partwise>$extra<part-list><score-part id="P1">'
    '<part-name>V</part-name></score-part></part-list><part id="P1">'
    '<measure number="1"><attributes><divisions>2</divisions></attributes>'
    '<note><pitch><step>A</step><octave>4</octave></pitch><duration>1</duration>'
    '<type>eighth</type><notations><slur type="start"/></notations></note>'
    '<note><pitch><step>A</step><octave>4</octave></pitch><duration>1</duration>'
    '<type>eighth</type>$accidental<notations><slur type="stop"/></notations></note>'
    '<note><pitch><step>B</step><octave>4</octave></pitch><duration>2</duration>'
    '<type>quarter</type></note>'
    '</measure></part></score-partwise>';

void main() {
  test('counts the slurs that look like ties, without changing anything', () {
    expect(MusicXmlNormalizer.slurTieCount(_score()), 1);
  });

  test('kept slurs are marked and no longer counted', () {
    final kept = MusicXmlNormalizer.keepSlurs(_score());
    expect(MusicXmlNormalizer.slursKept(kept), isTrue);
    expect(MusicXmlNormalizer.slurTieCount(kept), 0);
    // The slurs are still there, and the mark sits in <identification>,
    // ahead of the part-list.
    expect(kept, contains('<slur type="start"/>'));
    expect(kept.indexOf('<identification>'),
        lessThan(kept.indexOf('<part-list>')));
    // Marking twice changes nothing.
    expect(MusicXmlNormalizer.keepSlurs(kept), kept);
  });

  test('the mark joins an existing <miscellaneous>', () {
    final kept = MusicXmlNormalizer.keepSlurs(_score(
        extra: '<identification><miscellaneous><miscellaneous-field name="x">1'
            '</miscellaneous-field></miscellaneous></identification>'));
    expect('<miscellaneous>'.allMatches(kept), hasLength(1));
    expect(MusicXmlNormalizer.slursKept(kept), isTrue);
  });

  test('converting makes a tie, and the held note drops its sign', () {
    final tied = MusicXmlNormalizer.slursToTies(
        _score(accidental: '<accidental>natural</accidental>'));
    expect(tied, contains('<tie type="start"/>'));
    expect(tied, contains('<tied type="stop"/>'));
    expect(tied, isNot(contains('<accidental>')));
    expect(MusicXmlNormalizer.slurTieCount(tied), 0);
  });
}
