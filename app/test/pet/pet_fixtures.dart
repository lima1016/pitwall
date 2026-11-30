// 펫 애니메이션 테스트가 같이 쓰는 SVG.
// [animatedPetSvg]는 사용자가 올린 펫(viewBox 1080, base64 PNG 그룹 + CSS @keyframes)과 같은 구조를
// 작게 줄인 것이다: defs 안 plate 이미지를 use로 그리고, flower 흔들기, ring 회전 안 kid hop 두 개,
// .mote 두 개(인라인 style로 길이·delay), .fall 안 정적 transform 그룹 안 .flut.

/// 1×1 투명 PNG.
const tinyPng =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

const _css =
    '#flower{transform-box:view-box;transform-origin:50px 50px;animation:fsway 3.2s ease-in-out infinite}'
    '@keyframes fsway{0%,100%{transform:rotate(-7deg)}50%{transform:rotate(7deg)}}'
    '#kid0{transform-box:view-box;transform-origin:20px 50px;animation:hop 1.1s ease-in-out -0.22s infinite}'
    '#kid1{transform-box:view-box;transform-origin:80px 50px;animation:hop 1.1s ease-in-out -0.66s infinite}'
    '@keyframes hop{0%,100%{transform:scale(1) rotate(0)}30%{transform:scale(1.05) rotate(-2deg)}'
    '55%{transform:scale(1.015) rotate(1.5deg)}75%{transform:scale(1) rotate(0)}}'
    '#ring{transform-box:view-box;transform-origin:50px 50px;animation:spin 40s linear infinite}'
    '@keyframes spin{to{transform:rotate(360deg)}}'
    '.mote{animation:mote 7s ease-in-out infinite}'
    '@keyframes mote{0%,100%{opacity:0;transform:translate(0,0)}50%{opacity:1;transform:translate(6px,-18px)}}'
    '.fall{animation:fall 13s linear infinite}'
    '@keyframes fall{0%{transform:translate(0,-30px)}100%{transform:translate(12px,110px)}}'
    '.flut{animation:flut 2.5s ease-in-out infinite alternate}'
    '@keyframes flut{0%{transform:translateX(-16px) rotate(-60deg)}100%{transform:translateX(16px) rotate(70deg)}}';

const animatedPetSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="50" height="50">\n'
    '<style>$_css</style>\n'
    '<defs>\n'
    '<image id="plate" width="100" height="100" href="$tinyPng"/>\n'
    '<radialGradient id="moteg"><stop offset="0" stop-color="#fffdf0"/>'
    '<stop offset="1" stop-color="#fffdf0" stop-opacity="0"/></radialGradient>\n'
    '<radialGradient id="unused"><stop offset="0" stop-color="#000"/></radialGradient>\n'
    '<mask id="edge" maskUnits="userSpaceOnUse" x="0" y="0" width="100" height="100">'
    '<rect x="5" y="5" width="90" height="90" fill="#fff"/></mask>\n'
    '</defs>\n'
    '<g mask="url(#edge)">\n'
    '<use href="#plate"/>\n'
    '<g id="flower"><image id="flowerimg" x="40" y="40" width="20" height="20" href="$tinyPng"/></g>\n'
    '</g>\n'
    '<g><g id="ring">'
    '<g id="kid0"><image id="kid0img" x="10" y="40" width="20" height="20" href="$tinyPng"/></g>'
    '<g id="kid1"><image id="kid1img" x="70" y="40" width="20" height="20" href="$tinyPng"/></g>'
    '</g></g>\n'
    '<circle class="mote" style="animation-duration:8.2s;animation-delay:-8.5s" cx="60" cy="70" r="2" fill="url(#moteg)"/>\n'
    '<circle class="mote" style="animation-duration:6.9s;animation-delay:-2.2s" cx="30" cy="20" r="2" fill="url(#moteg)"/>\n'
    '<g class="fall" style="animation-duration:13.5s;animation-delay:-11.3s">'
    '<g transform="translate(10,0) scale(1.3)"><g class="flut" style="animation-duration:2.9s">'
    '<ellipse rx="3.2" ry="8" fill="#ffffff" stroke="#d9cfb4" stroke-width="0.8"/></g></g></g>\n'
    '</svg>\n';

/// 저마다 delay가 다른 원 [n]개. 원 하나가 층 하나.
String manyMotesSvg(int n) {
  final b = StringBuffer(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
    '<style>.m{animation:mo 3s linear infinite}@keyframes mo{50%{opacity:0}}</style>',
  );
  for (var i = 0; i < n; i++) {
    b.write('<circle class="m" style="animation-delay:-${i / 10}s" cx="${i % 100}" cy="50" r="1"/>');
  }
  b.write('</svg>');
  return b.toString();
}
