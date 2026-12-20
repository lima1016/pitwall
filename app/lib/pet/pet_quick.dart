// 펫 빠른 패널 (#30). 사이드바 아래쪽 줄 오른쪽 끝의 펫 버튼을 누르면
// 그 버튼 위에 작은 팝오버를 띄우고, 안에는 설정 UI(PetSettingsPane, 같은 위젯 하나)를 그대로 넣는다.
// 바꾼 값은 컨트롤러가 바로 반영·저장한다. Esc·바깥 클릭·[닫기]로 닫힌다.
// 펫 그림은 그대로 클릭을 통과시킨다(IgnorePointer). 패널은 펫이 아니라 이 버튼으로 연다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../theme/tokens.dart';
import '../ui/common.dart';
import '../ui/top_bar.dart' show TopBarIconButton;
import 'pet_controller.dart';
import 'pet_menu.dart';
import 'pet_overlay.dart';

/// 팝오버 최대 폭. 창이 좁으면 창 폭 - 양쪽 [_margin].
const _maxWidth = 300.0;

/// 팝오버와 창 가장자리 사이 최소 거리.
const _margin = 8.0;

/// 팝오버 아래 끝과 버튼 위 끝 사이.
const _gap = 6.0;

/// 사이드바 아래쪽 줄의 펫 버튼. 펫 컨트롤러가 없으면(테스트) 그리지 않는다.
/// 켜져 있으면 채운 아이콘, 꺼져 있으면 윤곽 아이콘. 이 위젯만 컨트롤러를 들어 사이드바 전체는 다시 그리지 않는다.
class PetQuickButton extends StatelessWidget {
  const PetQuickButton({super.key, this.besideX, this.rail = false});

  /// 패널을 이 x(화면 좌표, 보통 사이드바 오른쪽 끝)의 오른쪽에 띄운다. 없으면 버튼 오른쪽 끝.
  final double? besideX;

  /// 접힌 띠의 30px 버튼(설정 ⚙과 같은 모양). 아니면 사이드바 아래 줄 버튼.
  final bool rail;

  @override
  Widget build(BuildContext context) {
    final pet = PetScope.maybeOf(context);
    if (pet == null) return const SizedBox.shrink();
    final icon = pet.settings.enabled ? Icons.pets : Icons.pets_outlined;
    void open() {
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      showPetQuickPanel(context, pet: pet, anchor: box.localToGlobal(Offset.zero) & box.size, besideX: besideX);
    }

    if (rail) {
      return TopBarIconButton(key: const ValueKey('pet-quick'), icon: icon, tooltip: L.petQuickOpen, onPressed: open);
    }
    return PwIconButton(key: const ValueKey('pet-quick'), icon: icon, tooltip: L.petQuickOpen, onPressed: open);
  }
}

/// [anchor](버튼의 화면 좌표) 위에 펫 빠른 패널을 띄운다.
Future<void> showPetQuickPanel(BuildContext context, {required PetController pet, required Rect anchor, double? besideX}) =>
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: L.windowClose,
      // 팝오버라 뒤를 어둡게 하지 않는다.
      barrierColor: const Color(0x00000000),
      transitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (context, _, _) => PetQuickPanel(pet: pet, anchor: anchor, besideX: besideX),
      transitionBuilder: (context, animation, _, child) => FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
        child: child,
      ),
    );

/// 버튼 오른쪽(사이드바 바깥)에 아래를 맞춰 뜨는 팝오버. 사이드바 아래의 펫을 가리지 않아
/// 바꾼 값이 펫에 어떻게 보이는지 바로 본다. 오른쪽에 자리가 없으면 버튼 위에 띄운다.
/// 높이는 남는 공간까지이고 넘치면 안에서 스크롤한다.
class PetQuickPanel extends StatelessWidget {
  const PetQuickPanel({super.key, required this.pet, required this.anchor, this.besideX});
  final PetController pet;
  final Rect anchor;

  /// [PetQuickButton.besideX].
  final double? besideX;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final screen = MediaQuery.sizeOf(context);
    final width = math.max(0.0, math.min(_maxWidth, screen.width - _margin * 2));
    final edge = math.max(anchor.right, besideX ?? anchor.right) + _gap;
    final beside = edge + width <= screen.width - _margin;
    final left = beside
        ? edge
        : (anchor.right - width).clamp(_margin, math.max(_margin, screen.width - _margin - width)).toDouble();
    final bottom = beside ? math.max(_margin, screen.height - anchor.bottom) : math.max(_margin, screen.height - anchor.top + _gap);
    final maxHeight = math.max(0.0, screen.height - bottom - _margin);
    return Stack(
      children: [
        // 대화상자의 투명한 막이 펫을 덮어도 펫을 끌 수 있게, 펫 자리에 같은 손잡이를 둔다(pet_grip.dart).
        // 패널보다 아래에 두어 패널과 겹치는 곳은 패널이 받는다. 펫을 끄는 것은 바깥 누르기가 아니라 패널은 열린 채.
        ListenableBuilder(
          listenable: pet.grip,
          builder: (context, _) {
            final r = pet.grip.rect;
            return r == null
                ? const SizedBox.shrink()
                : Positioned.fromRect(
                    rect: r,
                    child: PetGripArea(key: const ValueKey('pet-quick-grip'), grip: pet.grip),
                  );
          },
        ),
        Positioned(
          left: left,
          bottom: bottom,
          width: width,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Material(
              key: const ValueKey('pet-quick-panel'),
              color: p.surface,
              elevation: 8,
              shadowColor: const Color(0x40000000),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(R.lg),
                side: BorderSide(color: p.line),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(S.s3, S.s2, S.s2, S.s2),
                    child: Row(
                      children: [
                        Icon(Icons.pets, size: 14, color: p.muted),
                        const SizedBox(width: S.s2),
                        Expanded(
                          child: Text(
                            L.petTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 13, weight: 590, color: p.fg),
                          ),
                        ),
                        PwIconButton(
                          key: const ValueKey('pet-quick-close'),
                          icon: Icons.close,
                          tooltip: L.windowClose,
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: p.lineSoft),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(S.s3, S.s2 + 2, S.s3, S.s3),
                      child: PetSettingsPane(pet: pet),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
