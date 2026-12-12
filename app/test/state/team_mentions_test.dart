// 본문의 @멘션 해석: 받는 사람, 강조 범위, 입력 중 자동완성 질의.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/team_mentions.dart';

Session sess(String id, String name) =>
    Session.fromJson({'id': id, 'project_id': 'p1', 'workspace': r'C:\git\app', 'name': name})!;

void main() {
  final members = [sess('s1', 'inje'), sess('s2', 'okayama'), sess('s3', 'oka')];

  test('no_mention_goes_to_everyone', () => expect(mentionTargets('다들 결제 쪽부터', members), isNull));
  test('all_wins', () => expect(mentionTargets('@inje 하고 @all', members), isNull));
  test(
    'names_in_order_without_duplicates',
    () => expect(mentionTargets('@okayama 그리고 @inje, @okayama', members), ['s2', 's1']),
  );
  test('longest_name_wins_over_prefix', () => expect(mentionTargets('@okayama 봐줘', members), ['s2']));
  test('prefix_name_alone_matches_short_member', () => expect(mentionTargets('@oka 봐줘', members), ['s3']));
  test('email_like_is_not_a_mention', () => expect(mentionTargets('a@inje', members), isNull));
  test('unknown_name_is_text', () => expect(mentionTargets('@nobody 안녕', members), isNull));
  test('name_followed_by_word_char_is_not_a_mention', () => expect(mentionTargets('@injex', members), isNull));
  test('closing_bracket_and_end_ok', () {
    expect(mentionTargets('(@inje)', members), isNull, reason: '@ 앞이 공백이 아니다');
    expect(mentionTargets('( @inje)', members), ['s1']);
    expect(mentionTargets('끝 @inje', members), ['s1']);
  });

  test(
    'spans_cover_at_and_name',
    () => expect(
      mentionSpans('hi @inje!', ['inje']).single,
      isA<MentionSpan>().having((s) => s.start, 'start', 3).having((s) => s.end, 'end', 8),
    ),
  );
  test('spans_include_all', () {
    final s = mentionSpans('@all 모여', ['inje']).single;
    expect((s.start, s.end), (0, 4));
  });

  test('query_after_at', () {
    expect(mentionQuery('좋아 @ok', 6), (start: 3, query: 'ok'));
    expect(mentionQuery('좋아 @ok 다음', 9), isNull);
    expect(mentionQuery('a@ok', 4), isNull);
    expect(mentionQuery('@', 1), (start: 0, query: ''));
  });
}
