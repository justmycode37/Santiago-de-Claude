// The iPhone app's texts as apps/ios/scripts/check-strings.mjs finds them in the Swift code (apps/ios/scripts/swift-texts.mjs).
//   node apps/web/tests/test_swift_texts.mts
import { eq, finish, group, test } from './test-util.mts';

const { shape, texts } = await import(new URL('../../ios/scripts/swift-texts.mjs', import.meta.url).href);
const found = (code: string): string[] =>
  texts([{ file: 'A.swift', code }]).map((t: { text: string }) => t.text.replaceAll('\u0001', '%@'));

group('Texts in the Swift code');
test('with values, handed on by a view of ours, and from a function that makes one', () => {
  eq(found(String.raw`let a = String(localized: "\(n) stops to \(name(of: "x"))")`), ['%@ stops to %@']);
  eq(
    found('func row(_ symbol: String, _ title: LocalizedStringKey) {}\nrow("tram", "Next stop")'),
    ['Next stop'],
    'not the symbol before it',
  );
  eq(
    found(
      'struct Row { let title: LocalizedStringKey; var symbol = "" }\nRow(title: isOn ? "On" : "Off", symbol: "tram")',
    ),
    ['On', 'Off'],
  );
  eq(found('var title: LocalizedStringKey { switch self { case .a: "One"; case .b: "Two" } }'), ['One', 'Two']);
});
test('no comment, no name and no key of a table', () => {
  eq(found('// Text("old")\nText(verbatim: "IC 1")\nImage(systemName: "tram")'), []);
});
test('a text of the catalog and of the code are one', () => {
  eq(shape('%lld of %2$@, 5%%'), shape('%@ of %@, 5%%'));
});
finish('swift texts');
