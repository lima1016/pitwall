import 'package:pitwall_app/pet/mong_motion.dart';

// 비교 시안의 60fps 기준 전환 프레임과 원화 열. 모든 동작은 첫 번째 자세로 시작한다.
const mongPoseChanges = <MongMotion, Map<int, int>>{
  MongMotion.plush: {26: 1, 56: 2, 80: 3, 105: 2, 129: 3, 158: 2, 183: 3, 206: 2, 223: 1, 248: 0},
  MongMotion.roll: {30: 1, 57: 2, 83: 1, 112: 2, 146: 3, 245: 0},
  MongMotion.ball: {23: 1, 44: 2, 75: 3, 114: 1, 126: 0},
  MongMotion.typing: {17: 1, 35: 0, 51: 1, 60: 2, 83: 1, 94: 3, 123: 0},
  MongMotion.read: {32: 1, 68: 2, 98: 3, 122: 1, 133: 0},
  MongMotion.bark: {17: 1, 32: 2, 46: 1, 60: 3, 81: 0},
  MongMotion.bell: {22: 1, 49: 2, 59: 1, 80: 2, 91: 1, 101: 3, 129: 0},
  MongMotion.beg: {22: 1, 47: 2, 70: 3, 93: 2, 113: 1, 128: 0},
  MongMotion.trophy: {12: 1, 23: 2, 49: 3},
  MongMotion.horn: {11: 1, 22: 2, 48: 3},
  MongMotion.frisbee: {11: 1, 28: 2, 49: 3},
};
