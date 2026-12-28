import * as T from 'three';

export function compareViews(current, rust, P) {
  const renderer = new T.WebGLRenderer({ antialias: false });
  renderer.setSize(1024, 768);
  const gl = renderer.getContext();
  const scene = new T.Scene(),
    sun = new T.DirectionalLight(0xffffff, 1.4);
  sun.position.set(-300, 600, 400);
  scene.add(new T.HemisphereLight(0xffffff, P.hemi, 2.2), sun);
  scene.background = new T.Color(P.bg);
  const pixels = (group, camera, plan) => {
    for (let i = 0; i < group.children.length; i += 2) {
      const line = group.children[i],
        mesh = group.children[i + 1];
      line.visible = mesh.visible = !plan || mesh.userData.level === -1;
    }
    scene.add(group);
    renderer.render(scene, camera);
    scene.remove(group);
    const rgba = new Uint8Array(1024 * 768 * 4);
    gl.readPixels(0, 0, 1024, 768, gl.RGBA, gl.UNSIGNED_BYTE, rgba);
    if (gl.getError() !== gl.NO_ERROR || gl.isContextLost()) throw Error('WebGL readback failed');
    return new Uint32Array(rgba.buffer);
  };
  return [false, true].map((plan) => {
    const camera = new T.PerspectiveCamera(38, 4 / 3, 1, 6000);
    if (plan) {
      camera.up.set(0, 0, -1);
      camera.position.set(171, 610, -19);
      camera.lookAt(171, -11, -19);
    } else {
      camera.position.set(590, 740, 1022);
      camera.lookAt(-22, 12, -2);
    }
    const a = pixels(current, camera, plan),
      b = pixels(rust, camera, plan);
    let foreground = 0,
      different = 0;
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== a[0]) foreground++;
      if (a[i] !== b[i]) different++;
    }
    return { plan, foreground, different };
  });
}
