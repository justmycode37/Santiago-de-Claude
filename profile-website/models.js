import * as THREE from './vendor/three.module.min.js';

/**
 * Dark-field studio softbox environment map for photorealistic glass & metal reflections
 * against a pitch-black background. Returns `{ texture, dispose }` so callers can
 * cleanly regenerate the GPU render target on `webglcontextrestored`.
 */
export function createStudioEnvironment(renderer) {
  const pmrem = new THREE.PMREMGenerator(renderer);
  pmrem.compileEquirectangularShader();

  const envScene = new THREE.Scene();
  envScene.background = new THREE.Color(0x000000);

  const addSoftbox = (w, h, color, intensity, pos, lookAt) => {
    const mat = new THREE.MeshBasicMaterial({
      color: new THREE.Color(color).multiplyScalar(intensity),
      side: THREE.DoubleSide,
    });
    const mesh = new THREE.Mesh(new THREE.PlaneGeometry(w, h), mat);
    mesh.position.set(...pos);
    mesh.lookAt(...lookAt);
    envScene.add(mesh);
  };

  // Crisp vertical studio rim strips (key left, cool right, warm top fill)
  addSoftbox(2.2, 9.5, 0xffffff, 2.8, [-6.2, 2.2, 4.4], [0, 0, 0]);
  addSoftbox(1.5, 8.5, 0xdcecff, 2.4, [6.4, 2.6, 3.8], [0, 0, 0]);
  addSoftbox(5.5, 1.4, 0xfff3de, 1.6, [0.4, 7.2, 2.5], [0, 0, 0]);
  addSoftbox(1.1, 5.5, 0xffd7a0, 1.15, [-4.5, -3.5, 5.2], [0, 0, 0]);
  addSoftbox(1.4, 6.0, 0xc8deff, 1.3, [4.8, -1.8, -5.0], [0, 0, 0]);

  const rt = pmrem.fromScene(envScene, 0.035);
  pmrem.dispose();
  envScene.traverse((obj) => {
    if (obj.isMesh) {
      obj.geometry.dispose();
      obj.material.dispose();
    }
  });
  return {
    texture: rt.texture,
    dispose() {
      rt.dispose();
    },
  };
}

/**
 * Smooth exponential radial glow sprite texture.
 */
export function createRadialGlowTexture(stops, size = 256) {
  const canvas = document.createElement('canvas');
  canvas.width = size;
  canvas.height = size;
  const ctx = canvas.getContext('2d');
  const half = size / 2;
  const grad = ctx.createRadialGradient(half, half, 0, half, half, half);
  for (const [offset, color] of stops) {
    grad.addColorStop(offset, color);
  }
  ctx.fillStyle = grad;
  ctx.fillRect(0, 0, size, size);
  const tex = new THREE.CanvasTexture(canvas);
  tex.colorSpace = THREE.SRGBColorSpace;
  return tex;
}

/**
 * Procedural brushed champagne-aluminum / brass texture set for the Edison screw base.
 */
function createBrushedMetalTextures() {
  const w = 512;
  const h = 256;

  const albedoCanvas = document.createElement('canvas');
  albedoCanvas.width = w;
  albedoCanvas.height = h;
  const actx = albedoCanvas.getContext('2d');

  const roughCanvas = document.createElement('canvas');
  roughCanvas.width = w;
  roughCanvas.height = h;
  const rctx = roughCanvas.getContext('2d');

  const baseGrad = actx.createLinearGradient(0, 0, 0, h);
  baseGrad.addColorStop(0.0, '#c9beaa');
  baseGrad.addColorStop(0.35, '#d7ccb8');
  baseGrad.addColorStop(0.75, '#bfb39e');
  baseGrad.addColorStop(1.0, '#a89c86');
  actx.fillStyle = baseGrad;
  actx.fillRect(0, 0, w, h);

  rctx.fillStyle = '#424242';
  rctx.fillRect(0, 0, w, h);

  let seed = 1337;
  const rand = () => {
    seed = (seed * 16807) % 2147483647;
    return (seed - 1) / 2147483646;
  };
  for (let y = 0; y < h; y++) {
    const delta = (rand() - 0.5) * 26;
    const alpha = 0.08 + rand() * 0.14;
    actx.fillStyle = delta > 0 ? `rgba(255,250,240,${alpha})` : `rgba(38,32,24,${alpha})`;
    actx.fillRect(0, y, w, 1);

    const rVal = Math.max(25, Math.min(130, Math.round(62 + (rand() - 0.5) * 44)));
    rctx.fillStyle = `rgb(${rVal},${rVal},${rVal})`;
    rctx.fillRect(0, y, w, 1);
  }

  const map = new THREE.CanvasTexture(albedoCanvas);
  map.wrapS = map.wrapT = THREE.RepeatWrapping;
  map.colorSpace = THREE.SRGBColorSpace;

  const roughnessMap = new THREE.CanvasTexture(roughCanvas);
  roughnessMap.wrapS = roughnessMap.wrapT = THREE.RepeatWrapping;

  return { map, roughnessMap };
}

/**
 * True parametric 3D helical Edison E27 screw thread geometry with outward normals.
 */
function createEdisonScrewGeometry({
  yTop = -0.42,
  yBottom = -0.96,
  radiusTop = 0.345,
  radiusBottom = 0.312,
  turns = 4.35,
  threadDepth = 0.029,
  radialSegs = 88,
  heightSegs = 84,
} = {}) {
  const positions = [];
  const uvs = [];
  const indices = [];

  for (let iy = 0; iy <= heightSegs; iy++) {
    const v = iy / heightSegs;
    const y = THREE.MathUtils.lerp(yTop, yBottom, v);
    const baseR = THREE.MathUtils.lerp(radiusTop, radiusBottom, v);
    const edgeEnvelope =
      THREE.MathUtils.smoothstep(v, 0.0, 0.11) * (1 - THREE.MathUtils.smoothstep(v, 0.88, 1.0));

    for (let ix = 0; ix <= radialSegs; ix++) {
      const u = ix / radialSegs;
      const theta = u * Math.PI * 2;
      const helixPhase = (turns * v + u) * Math.PI * 2;
      const wave = Math.sin(helixPhase) + 0.16 * Math.sin(2 * helixPhase);
      const r = baseR + threadDepth * edgeEnvelope * wave;

      positions.push(Math.cos(theta) * r, y, Math.sin(theta) * r);
      uvs.push(u * 2, v);
    }
  }

  const stride = radialSegs + 1;
  for (let iy = 0; iy < heightSegs; iy++) {
    for (let ix = 0; ix < radialSegs; ix++) {
      const a = iy * stride + ix;
      const b = a + 1;
      const c = a + stride;
      const d = c + 1;
      indices.push(a, b, c, b, d, c);
    }
  }

  const geom = new THREE.BufferGeometry();
  geom.setAttribute('position', new THREE.Float32BufferAttribute(positions, 3));
  geom.setAttribute('uv', new THREE.Float32BufferAttribute(uvs, 2));
  geom.setIndex(indices);
  geom.computeVertexNormals();
  return geom;
}

/**
 * Builds an authentic coiled tungsten spring filament along an arch curve.
 */
function createCoiledFilamentGeometry() {
  const arch = new THREE.CatmullRomCurve3([
    new THREE.Vector3(-0.225, 0.67, 0.0),
    new THREE.Vector3(-0.185, 0.90, 0.03),
    new THREE.Vector3(-0.075, 0.99, 0.045),
    new THREE.Vector3(0.0, 0.89, 0.055),
    new THREE.Vector3(0.075, 0.99, 0.045),
    new THREE.Vector3(0.185, 0.90, 0.03),
    new THREE.Vector3(0.225, 0.67, 0.0),
  ]);

  const samples = 420;
  const coils = 66;
  const coilRadius = 0.017;
  const frames = arch.computeFrenetFrames(samples, false);
  const coilPts = [];

  for (let i = 0; i <= samples; i++) {
    const t = i / samples;
    const center = arch.getPointAt(t);
    const N = frames.normals[i];
    const B = frames.binormals[i];
    const taper =
      THREE.MathUtils.smoothstep(t, 0.0, 0.06) * (1 - THREE.MathUtils.smoothstep(t, 0.94, 1.0));
    const r = coilRadius * (0.18 + 0.82 * taper);
    const angle = t * coils * Math.PI * 2;
    const pt = center
      .clone()
      .addScaledVector(N, Math.cos(angle) * r)
      .addScaledVector(B, Math.sin(angle) * r);
    coilPts.push(pt);
  }

  const coilCurve = new THREE.CatmullRomCurve3(coilPts);
  return new THREE.TubeGeometry(coilCurve, 480, 0.0048, 6, false);
}

/**
 * Creates a photorealistic 3D incandescent A19 light bulb with glass envelope,
 * internal glass pinch & lead wires, coiled tungsten filament, helical E27 screw base,
 * black vitrite insulator, and bottom contact anchor for the white light stream.
 */
export function createRealisticLightBulb() {
  const group = new THREE.Group();

  // ---- 1. Outer A19 Glass Envelope (LatheGeometry, ordered bottom -> top for outward normals) ----
  const glassProfile = [
    new THREE.Vector2(0.358, -0.35),
    new THREE.Vector2(0.405, -0.19),
    new THREE.Vector2(0.495, 0.01),
    new THREE.Vector2(0.615, 0.24),
    new THREE.Vector2(0.71, 0.49),
    new THREE.Vector2(0.735, 0.74),
    new THREE.Vector2(0.685, 0.97),
    new THREE.Vector2(0.56, 1.17),
    new THREE.Vector2(0.38, 1.31),
    new THREE.Vector2(0.18, 1.385),
    new THREE.Vector2(0.001, 1.40),
  ];
  const glassCurve = new THREE.SplineCurve(glassProfile);
  const glassPts = glassCurve.getPoints(72);
  const glassGeom = new THREE.LatheGeometry(glassPts, 96);

  const glassMat = new THREE.MeshPhysicalMaterial({
    color: new THREE.Color(0xf6f9ff),
    transparent: true,
    opacity: 0.22,
    roughness: 0.035,
    metalness: 0.02,
    ior: 1.52,
    clearcoat: 1.0,
    clearcoatRoughness: 0.025,
    specularIntensity: 1.0,
    envMapIntensity: 2.35,
    depthWrite: false,
    side: THREE.FrontSide,
  });
  const glassMesh = new THREE.Mesh(glassGeom, glassMat);
  glassMesh.renderOrder = 6;
  group.add(glassMesh);

  // Inner glass Fresnel & incandescent warm internal scatter shader
  const fresnelUniforms = {
    uPower: { value: 0.0 },
    uReveal: { value: 0.0 },
  };
  const glassRimMat = new THREE.ShaderMaterial({
    uniforms: fresnelUniforms,
    transparent: true,
    depthWrite: false,
    blending: THREE.AdditiveBlending,
    vertexShader: `
      varying vec3 vNormalV;
      varying vec3 vViewDir;
      varying vec3 vLocalPos;
      void main() {
        vLocalPos = position;
        vec4 mvPos = modelViewMatrix * vec4(position, 1.0);
        vNormalV = normalize(normalMatrix * normal);
        vViewDir = normalize(-mvPos.xyz);
        gl_Position = projectionMatrix * mvPos;
      }
    `,
    fragmentShader: `
      uniform float uPower;
      uniform float uReveal;
      varying vec3 vNormalV;
      varying vec3 vViewDir;
      varying vec3 vLocalPos;
      void main() {
        vec3 N = normalize(vNormalV);
        vec3 V = normalize(vViewDir);
        float ndotv = abs(dot(N, V));
        float fresnel = pow(1.0 - ndotv, 2.8);
        float rimSharp = pow(1.0 - ndotv, 5.2);

        // Specular studio highlight bands along curved glass envelope
        vec3 lightDirA = normalize(vec3(-0.62, 0.55, 0.56));
        vec3 halfA = normalize(lightDirA + V);
        float specA = pow(max(dot(N, halfA), 0.0), 72.0);

        vec3 lightDirB = normalize(vec3(0.70, 0.35, 0.45));
        vec3 halfB = normalize(lightDirB + V);
        float specB = pow(max(dot(N, halfB), 0.0), 96.0);

        // Warm incandescent glow concentrated around the filament & refracting down the glass neck
        float distFil = length(vLocalPos - vec3(0.0, 0.84, 0.0));
        float warmScatter = exp(-distFil * 2.1) * uPower;
        float neckWarm = (1.0 - smoothstep(-0.35, 0.15, vLocalPos.y)) * 0.25 * uPower;

        vec3 coolGlass = vec3(0.82, 0.90, 1.0);
        vec3 warmGlass = vec3(1.0, 0.84, 0.54);
        vec3 rimColor = mix(coolGlass * 0.42, warmGlass * 1.05, uPower);

        vec3 col = rimColor * fresnel * (0.28 + 0.56 * uPower);
        col += vec3(1.0, 0.96, 0.88) * rimSharp * (0.22 + 0.42 * uPower);
        col += vec3(0.95, 0.98, 1.0) * (specA * 0.70 + specB * 0.46) * (0.45 + 0.55 * uPower);
        col += vec3(1.0, 0.78, 0.42) * (warmScatter * 0.42 + neckWarm * 0.26);

        float alpha = clamp((fresnel * 0.65 + specA * 0.85 + specB * 0.6 + warmScatter * 0.5) * uReveal, 0.0, 0.92);
        col = min(col * uReveal, vec3(1.0));
        gl_FragColor = vec4(col, alpha);
      }
    `,
  });
  const glassRimMesh = new THREE.Mesh(glassGeom, glassRimMat);
  glassRimMesh.scale.setScalar(0.996);
  glassRimMesh.renderOrder = 7;
  group.add(glassRimMesh);

  // ---- 2. Internal Glass Stem, Pinch Seal & Arbor Rod ----
  const stemMat = new THREE.MeshPhysicalMaterial({
    color: new THREE.Color(0xe6edf8),
    transparent: true,
    opacity: 0.42,
    roughness: 0.14,
    metalness: 0.0,
    ior: 1.5,
    clearcoat: 0.8,
    specularIntensity: 1.0,
    envMapIntensity: 1.5,
    depthWrite: false,
  });
  const stemProfile = [
    new THREE.Vector2(0.16, -0.34),
    new THREE.Vector2(0.11, -0.22),
    new THREE.Vector2(0.082, -0.05),
    new THREE.Vector2(0.072, 0.12),
    new THREE.Vector2(0.032, 0.19),
    new THREE.Vector2(0.022, 0.44),
    new THREE.Vector2(0.055, 0.47),
    new THREE.Vector2(0.052, 0.50),
    new THREE.Vector2(0.001, 0.52),
  ];
  const stemMesh = new THREE.Mesh(new THREE.LatheGeometry(stemProfile, 36), stemMat);
  stemMesh.renderOrder = 3;
  group.add(stemMesh);

  const pinchMesh = new THREE.Mesh(new THREE.BoxGeometry(0.185, 0.16, 0.045), stemMat);
  pinchMesh.position.set(0, 0.13, 0);
  pinchMesh.renderOrder = 3;
  group.add(pinchMesh);

  // ---- 3. Lead-in Electrodes & Support Wires ----
  const wireMat = new THREE.MeshStandardMaterial({
    color: new THREE.Color(0x9ca4b0),
    metalness: 0.95,
    roughness: 0.24,
  });

  const makeWire = (pts, radius) => {
    const curve = new THREE.CatmullRomCurve3(pts);
    return new THREE.Mesh(new THREE.TubeGeometry(curve, 24, radius, 8, false), wireMat);
  };

  group.add(
    makeWire(
      [
        new THREE.Vector3(-0.055, -0.30, 0),
        new THREE.Vector3(-0.068, 0.14, 0),
        new THREE.Vector3(-0.155, 0.42, 0),
        new THREE.Vector3(-0.225, 0.67, 0),
      ],
      0.0105
    )
  );
  group.add(
    makeWire(
      [
        new THREE.Vector3(0.055, -0.30, 0),
        new THREE.Vector3(0.068, 0.14, 0),
        new THREE.Vector3(0.155, 0.42, 0),
        new THREE.Vector3(0.225, 0.67, 0),
      ],
      0.0105
    )
  );

  const supportTargets = [
    new THREE.Vector3(-0.12, 0.95, 0.04),
    new THREE.Vector3(0.0, 0.89, 0.055),
    new THREE.Vector3(0.12, 0.95, 0.04),
  ];
  for (const target of supportTargets) {
    group.add(
      makeWire(
        [
          new THREE.Vector3(target.x * 0.2, 0.48, 0.008),
          new THREE.Vector3(target.x * 0.65, 0.72, target.z * 0.6),
          target,
        ],
        0.0042
      )
    );
  }

  // ---- 4. Coiled Tungsten Filament + Incandescent Bloom Sprites ----
  const filamentGeom = createCoiledFilamentGeometry();
  const filamentMat = new THREE.MeshStandardMaterial({
    color: new THREE.Color(0x2a2d34),
    emissive: new THREE.Color(0x000000),
    emissiveIntensity: 0.0,
    metalness: 0.92,
    roughness: 0.35,
  });
  const filamentMesh = new THREE.Mesh(filamentGeom, filamentMat);
  filamentMesh.renderOrder = 4;
  group.add(filamentMesh);

  const coreGlowTex = createRadialGlowTexture([
    [0.0, 'rgba(255, 255, 250, 1.0)'],
    [0.18, 'rgba(255, 245, 210, 0.95)'],
    [0.42, 'rgba(255, 206, 122, 0.46)'],
    [0.72, 'rgba(255, 165, 68, 0.12)'],
    [1.0, 'rgba(255, 140, 40, 0.0)'],
  ]);
  const outerGlowTex = createRadialGlowTexture([
    [0.0, 'rgba(255, 240, 195, 0.75)'],
    [0.28, 'rgba(255, 202, 118, 0.32)'],
    [0.62, 'rgba(255, 162, 74, 0.08)'],
    [1.0, 'rgba(255, 140, 40, 0.0)'],
  ]);

  const filamentCoreSprite = new THREE.Sprite(
    new THREE.SpriteMaterial({
      map: coreGlowTex,
      transparent: true,
      opacity: 0,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    })
  );
  filamentCoreSprite.position.set(0, 0.89, 0.08);
  filamentCoreSprite.scale.set(1.05, 0.92, 1);
  filamentCoreSprite.renderOrder = 8;
  group.add(filamentCoreSprite);

  const filamentOuterSprite = new THREE.Sprite(
    new THREE.SpriteMaterial({
      map: outerGlowTex,
      transparent: true,
      opacity: 0,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    })
  );
  filamentOuterSprite.position.set(0, 0.84, 0.06);
  filamentOuterSprite.scale.set(2.85, 2.85, 1);
  filamentOuterSprite.renderOrder = 8;
  group.add(filamentOuterSprite);

  const internalLight = new THREE.PointLight(0xffd699, 0, 5.2, 1.6);
  internalLight.position.set(0, 0.82, 0.14);
  group.add(internalLight);

  // ---- 5. Metallic Collar, Helical Edison Screw Base & Vitrite Insulator ----
  const metalTextures = createBrushedMetalTextures();
  const baseMetalMat = new THREE.MeshStandardMaterial({
    map: metalTextures.map,
    roughnessMap: metalTextures.roughnessMap,
    metalness: 0.92,
    roughness: 0.28,
    envMapIntensity: 1.65,
  });

  const collarProfile = [
    new THREE.Vector2(0.345, -0.43),
    new THREE.Vector2(0.362, -0.415),
    new THREE.Vector2(0.372, -0.355),
    new THREE.Vector2(0.362, -0.33),
  ];
  group.add(new THREE.Mesh(new THREE.LatheGeometry(collarProfile, 72), baseMetalMat));

  group.add(new THREE.Mesh(createEdisonScrewGeometry(), baseMetalMat));

  const lipProfile = [
    new THREE.Vector2(0.255, -1.0),
    new THREE.Vector2(0.30, -0.985),
    new THREE.Vector2(0.312, -0.955),
  ];
  group.add(new THREE.Mesh(new THREE.LatheGeometry(lipProfile, 64), baseMetalMat));

  const insulatorMat = new THREE.MeshPhysicalMaterial({
    color: new THREE.Color(0x111318),
    roughness: 0.12,
    metalness: 0.08,
    clearcoat: 1.0,
    clearcoatRoughness: 0.08,
    specularIntensity: 1.0,
    envMapIntensity: 1.6,
  });
  const insulatorProfile = [
    new THREE.Vector2(0.105, -1.14),
    new THREE.Vector2(0.185, -1.075),
    new THREE.Vector2(0.26, -0.995),
  ];
  group.add(new THREE.Mesh(new THREE.LatheGeometry(insulatorProfile, 64), insulatorMat));

  const contactMat = new THREE.MeshStandardMaterial({
    color: new THREE.Color(0xdcd6c8),
    metalness: 0.96,
    roughness: 0.22,
    emissive: new THREE.Color(0xffffff),
    emissiveIntensity: 0.0,
  });
  const contactProfile = [
    new THREE.Vector2(0.001, -1.204),
    new THREE.Vector2(0.042, -1.198),
    new THREE.Vector2(0.088, -1.178),
    new THREE.Vector2(0.106, -1.138),
  ];
  group.add(new THREE.Mesh(new THREE.LatheGeometry(contactProfile, 48), contactMat));

  const dischargeTex = createRadialGlowTexture([
    [0.0, 'rgba(255, 255, 255, 1.0)'],
    [0.25, 'rgba(235, 246, 255, 0.72)'],
    [0.6, 'rgba(210, 232, 255, 0.16)'],
    [1.0, 'rgba(200, 225, 255, 0.0)'],
  ]);
  const dischargeSprite = new THREE.Sprite(
    new THREE.SpriteMaterial({
      map: dischargeTex,
      transparent: true,
      opacity: 0,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    })
  );
  dischargeSprite.position.set(0, -1.21, 0.02);
  dischargeSprite.scale.set(0.65, 0.65, 1);
  dischargeSprite.renderOrder = 9;
  group.add(dischargeSprite);

  const bottomAnchor = new THREE.Object3D();
  bottomAnchor.position.set(0, -1.21, 0);
  group.add(bottomAnchor);

  const filamentCenterAnchor = new THREE.Object3D();
  filamentCenterAnchor.position.set(0, 0.82, 0);
  group.add(filamentCenterAnchor);

  const cCold = new THREE.Color(0x282b32);
  const cRed = new THREE.Color(0x9a1900);
  const cAmber = new THREE.Color(0xff7d1a);
  const cGold = new THREE.Color(0xffda8c);
  const cWhiteHot = new THREE.Color(0xfffaf0);
  const tmpColor = new THREE.Color();

  const baseWireColor = new THREE.Color(0x9ca4b0);
  const baseMetalColor = new THREE.Color(0xffffff);
  const baseInsulatorColor = new THREE.Color(0x111318);
  const baseContactColor = new THREE.Color(0xdcd6c8);

  function setState({ reveal, power, streamEmit, time, motionScale = 1 }) {
    group.visible = reveal > 0.002;
    if (!group.visible) return;

    const r = THREE.MathUtils.clamp(reveal, 0, 1);
    const microShimmer =
      1 + (Math.sin(time * 7.2) * 0.015 + Math.sin(time * 13.4) * 0.009) * motionScale;
    const p = THREE.MathUtils.clamp(power, 0, 1);
    const pFlicker = p * microShimmer;

    // Seamless pitch-black emergence (including clearcoat & dielectric specular attenuation)
    glassMat.opacity = 0.22 * r;
    glassMat.envMapIntensity = 2.35 * r;
    glassMat.clearcoat = r;
    glassMat.specularIntensity = r;
    stemMat.opacity = 0.42 * r;
    stemMat.envMapIntensity = 1.5 * r;
    stemMat.clearcoat = 0.8 * r;
    stemMat.specularIntensity = r;
    wireMat.color.copy(baseWireColor).multiplyScalar(r);
    wireMat.envMapIntensity = r;
    baseMetalMat.color.copy(baseMetalColor).multiplyScalar(r);
    baseMetalMat.envMapIntensity = 1.65 * r;
    insulatorMat.color.copy(baseInsulatorColor).multiplyScalar(r);
    insulatorMat.envMapIntensity = 1.6 * r;
    insulatorMat.clearcoat = r;
    insulatorMat.specularIntensity = r;
    contactMat.color.copy(baseContactColor).multiplyScalar(r);
    contactMat.envMapIntensity = r;
    fresnelUniforms.uReveal.value = r;
    fresnelUniforms.uPower.value = pFlicker;

    if (p < 0.25) {
      tmpColor.lerpColors(cCold, cRed, p / 0.25);
    } else if (p < 0.55) {
      tmpColor.lerpColors(cRed, cAmber, (p - 0.25) / 0.30);
    } else if (p < 0.82) {
      tmpColor.lerpColors(cAmber, cGold, (p - 0.55) / 0.27);
    } else {
      tmpColor.lerpColors(cGold, cWhiteHot, (p - 0.82) / 0.18);
    }

    filamentMat.emissive.copy(tmpColor);
    filamentMat.emissiveIntensity = pFlicker * 9.5;

    filamentCoreSprite.material.opacity = Math.pow(p, 1.35) * 0.96 * r * microShimmer;
    const coreScale = 0.72 + 0.58 * p;
    filamentCoreSprite.scale.set(coreScale * 1.12, coreScale * 0.95, 1);

    filamentOuterSprite.material.opacity = Math.pow(p, 1.55) * 0.72 * r * microShimmer;
    const outerScale = 1.9 + 1.35 * p;
    filamentOuterSprite.scale.set(outerScale, outerScale, 1);

    internalLight.intensity = pFlicker * 11.5 * r;
    internalLight.color.lerpColors(cAmber, cWhiteHot, THREE.MathUtils.smoothstep(p, 0.25, 1.0));

    const e = THREE.MathUtils.clamp(streamEmit, 0, 1);
    contactMat.emissiveIntensity = e * 4.5;
    dischargeSprite.material.opacity = e * 0.92 * r;
    const dScale = 0.38 + e * 0.58 + Math.sin(time * 18) * 0.04 * e * motionScale;
    dischargeSprite.scale.set(dScale, dScale, 1);
  }

  return { group, bottomAnchor, filamentCenterAnchor, setState };
}

// Rocket hull profile shared between geometry construction and exact helix-clearance queries
const ROCKET_HULL_PROFILE = [
  new THREE.Vector2(0.19, -0.96),
  new THREE.Vector2(0.245, -0.88),
  new THREE.Vector2(0.295, -0.72),
  new THREE.Vector2(0.328, -0.45),
  new THREE.Vector2(0.34, -0.05),
  new THREE.Vector2(0.336, 0.34),
  new THREE.Vector2(0.302, 0.68),
  new THREE.Vector2(0.232, 0.99),
  new THREE.Vector2(0.138, 1.26),
  new THREE.Vector2(0.052, 1.46),
  new THREE.Vector2(0.008, 1.555),
  new THREE.Vector2(0.0005, 1.57),
];

/**
 * Returns the rocket's exact outer hull radius (in rocket local units) at a given local Y,
 * so the 3D helical light stream stays cleanly outside the ogive nosecone silhouette.
 */
export function getRocketHullRadius(y) {
  if (y <= ROCKET_HULL_PROFILE[0].y) return ROCKET_HULL_PROFILE[0].x;
  const last = ROCKET_HULL_PROFILE[ROCKET_HULL_PROFILE.length - 1];
  if (y >= last.y) return 0;
  for (let i = 0; i < ROCKET_HULL_PROFILE.length - 1; i++) {
    const a = ROCKET_HULL_PROFILE[i];
    const b = ROCKET_HULL_PROFILE[i + 1];
    if (y >= a.y && y <= b.y) {
      const f = (y - a.y) / (b.y - a.y || 1);
      return THREE.MathUtils.lerp(a.x, b.x, f);
    }
  }
  return 0;
}

/**
 * Procedural satin-ceramic + titanium aerospace panel textures for the rocket hull.
 */
function createRocketHullTextures() {
  const w = 1024;
  const h = 1024;

  const albedoCanvas = document.createElement('canvas');
  albedoCanvas.width = w;
  albedoCanvas.height = h;
  const actx = albedoCanvas.getContext('2d');

  const roughCanvas = document.createElement('canvas');
  roughCanvas.width = w;
  roughCanvas.height = h;
  const rctx = roughCanvas.getContext('2d');

  const metalCanvas = document.createElement('canvas');
  metalCanvas.width = w;
  metalCanvas.height = h;
  const mctx = metalCanvas.getContext('2d');

  actx.fillStyle = '#eaedf2';
  actx.fillRect(0, 0, w, h);
  rctx.fillStyle = '#5a5a5a';
  rctx.fillRect(0, 0, w, h);
  mctx.fillStyle = '#242424';
  mctx.fillRect(0, 0, w, h);

  const tipGrad = actx.createLinearGradient(0, 0, 0, h * 0.10);
  tipGrad.addColorStop(0, '#dde3ec');
  tipGrad.addColorStop(0.65, '#9ea8b8');
  tipGrad.addColorStop(1, '#303642');
  actx.fillStyle = tipGrad;
  actx.fillRect(0, 0, w, h * 0.10);
  rctx.fillStyle = '#383838';
  rctx.fillRect(0, 0, w, h * 0.10);
  mctx.fillStyle = '#e5e5e5';
  mctx.fillRect(0, 0, w, h * 0.10);

  const coneGrad = actx.createLinearGradient(0, h * 0.10, 0, h * 0.22);
  coneGrad.addColorStop(0, '#2a303c');
  coneGrad.addColorStop(0.5, '#1f242e');
  coneGrad.addColorStop(1, '#2d3440');
  actx.fillStyle = coneGrad;
  actx.fillRect(0, h * 0.10, w, h * 0.12);
  rctx.fillStyle = '#484848';
  rctx.fillRect(0, h * 0.10, w, h * 0.12);
  mctx.fillStyle = '#c8c8c8';
  mctx.fillRect(0, h * 0.10, w, h * 0.12);

  actx.fillStyle = '#cfd7e2';
  actx.fillRect(0, h * 0.22, w, h * 0.014);
  mctx.fillStyle = '#e8e8e8';
  mctx.fillRect(0, h * 0.22, w, h * 0.014);
  rctx.fillStyle = '#2d2d2d';
  rctx.fillRect(0, h * 0.22, w, h * 0.014);

  actx.fillStyle = '#292f3a';
  actx.fillRect(0, h * 0.55, w, h * 0.055);
  mctx.fillStyle = '#d4d4d4';
  mctx.fillRect(0, h * 0.55, w, h * 0.055);
  rctx.fillStyle = '#444444';
  rctx.fillRect(0, h * 0.55, w, h * 0.055);

  const aftGrad = actx.createLinearGradient(0, h * 0.82, 0, h);
  aftGrad.addColorStop(0, '#323845');
  aftGrad.addColorStop(0.5, '#20252f');
  aftGrad.addColorStop(1, '#161920');
  actx.fillStyle = aftGrad;
  actx.fillRect(0, h * 0.82, w, h * 0.18);
  mctx.fillStyle = '#d8d8d8';
  mctx.fillRect(0, h * 0.82, w, h * 0.18);
  rctx.fillStyle = '#464646';
  rctx.fillRect(0, h * 0.82, w, h * 0.18);

  actx.strokeStyle = 'rgba(20, 26, 36, 0.22)';
  actx.lineWidth = 2;
  for (const frac of [0.33, 0.44, 0.71, 0.82]) {
    actx.beginPath();
    actx.moveTo(0, h * frac);
    actx.lineTo(w, h * frac);
    actx.stroke();
  }
  actx.strokeStyle = 'rgba(20, 26, 36, 0.12)';
  actx.lineWidth = 1.5;
  for (let i = 0; i < 8; i++) {
    const x = (i / 8) * w;
    actx.beginPath();
    actx.moveTo(x, h * 0.235);
    actx.lineTo(x, h * 0.82);
    actx.stroke();
  }

  const map = new THREE.CanvasTexture(albedoCanvas);
  map.colorSpace = THREE.SRGBColorSpace;
  map.anisotropy = 4;

  const roughnessMap = new THREE.CanvasTexture(roughCanvas);
  const metalnessMap = new THREE.CanvasTexture(metalCanvas);

  return { map, roughnessMap, metalnessMap };
}

/**
 * Creates a sleek, photorealistic aerospace rocket with ceramic-titanium hull,
 * beveled swept fins, recessed sapphire porthole, gimbaled de Laval bell nozzle,
 * and properly anchored volumetric animated exhaust plume.
 */
export function createRealisticRocket() {
  const group = new THREE.Group();

  // ---- 1. Aerodynamic Ogive Fuselage (ordered aft -> nose for outward normals) ----
  const hullCurve = new THREE.SplineCurve(ROCKET_HULL_PROFILE);
  const hullPts = hullCurve.getPoints(72);
  const hullGeom = new THREE.LatheGeometry(hullPts, 96);

  const hullTex = createRocketHullTextures();
  const hullMat = new THREE.MeshPhysicalMaterial({
    map: hullTex.map,
    roughnessMap: hullTex.roughnessMap,
    metalnessMap: hullTex.metalnessMap,
    metalness: 0.92,
    roughness: 0.82,
    clearcoat: 0.42,
    clearcoatRoughness: 0.24,
    specularIntensity: 1.0,
    envMapIntensity: 1.75,
  });
  group.add(new THREE.Mesh(hullGeom, hullMat));

  // ---- 2. Recessed Aerospace Viewport (Porthole) ----
  const viewportGroup = new THREE.Group();
  viewportGroup.position.set(0, 0.46, 0.315);
  viewportGroup.rotation.x = -0.08;

  const bezelMat = new THREE.MeshStandardMaterial({
    color: new THREE.Color(0xcbd3df),
    metalness: 0.96,
    roughness: 0.18,
    envMapIntensity: 2.0,
  });
  viewportGroup.add(new THREE.Mesh(new THREE.TorusGeometry(0.105, 0.021, 20, 48), bezelMat));

  const lensMat = new THREE.MeshPhysicalMaterial({
    color: new THREE.Color(0x0c1b2e),
    emissive: new THREE.Color(0x163252),
    emissiveIntensity: 0.45,
    metalness: 0.1,
    roughness: 0.04,
    clearcoat: 1.0,
    clearcoatRoughness: 0.03,
    specularIntensity: 1.0,
    envMapIntensity: 2.4,
  });
  const lens = new THREE.Mesh(
    new THREE.SphereGeometry(0.102, 32, 16, 0, Math.PI * 2, 0, Math.PI * 0.48),
    lensMat
  );
  lens.rotation.x = Math.PI / 2;
  lens.scale.set(1, 1, 0.36);
  lens.position.z = -0.008;
  viewportGroup.add(lens);
  group.add(viewportGroup);

  // ---- 3. Three Swept Aerodynamic Fins (120° symmetric, rear fin pointing away from camera along -Z) ----
  const finShape = new THREE.Shape();
  finShape.moveTo(0.24, -0.18);
  finShape.bezierCurveTo(0.46, -0.44, 0.65, -0.76, 0.70, -1.10);
  finShape.lineTo(0.57, -1.15);
  finShape.bezierCurveTo(0.44, -0.96, 0.32, -0.88, 0.21, -0.90);
  finShape.closePath();

  const finGeom = new THREE.ExtrudeGeometry(finShape, {
    depth: 0.028,
    bevelEnabled: true,
    bevelThickness: 0.012,
    bevelSize: 0.01,
    bevelSegments: 4,
    curveSegments: 24,
  });
  finGeom.translate(0, 0, -0.014);

  const finMat = new THREE.MeshStandardMaterial({
    color: new THREE.Color(0x272d38),
    metalness: 0.88,
    roughness: 0.26,
    envMapIntensity: 1.85,
  });

  // +PI/2 points +X -> -Z (away from viewer); +PI/2 ± 2PI/3 places the two side fins cleanly left & right-front
  const finAngles = [Math.PI / 2, Math.PI / 2 + (Math.PI * 2) / 3, Math.PI / 2 - (Math.PI * 2) / 3];
  for (const angle of finAngles) {
    const fin = new THREE.Mesh(finGeom, finMat);
    fin.rotation.y = angle;
    group.add(fin);
  }

  // ---- 4. Gimbaled Bell Rocket Engine Nozzle + Glowing Throat ----
  const nozzleProfile = [
    new THREE.Vector2(0.095, -1.00),
    new THREE.Vector2(0.145, -1.12),
    new THREE.Vector2(0.202, -1.30),
    new THREE.Vector2(0.222, -1.30),
    new THREE.Vector2(0.205, -1.24),
    new THREE.Vector2(0.155, -1.10),
    new THREE.Vector2(0.115, -1.01),
    new THREE.Vector2(0.145, -0.94),
  ];
  const nozzleMat = new THREE.MeshStandardMaterial({
    color: new THREE.Color(0x2d313a),
    metalness: 0.94,
    roughness: 0.30,
    envMapIntensity: 1.7,
  });
  group.add(new THREE.Mesh(new THREE.LatheGeometry(nozzleProfile, 64), nozzleMat));

  for (const [ry, rr] of [
    [-1.08, 0.146],
    [-1.16, 0.181],
    [-1.24, 0.208],
  ]) {
    const ring = new THREE.Mesh(new THREE.TorusGeometry(rr, 0.0075, 10, 48), nozzleMat);
    ring.rotation.x = Math.PI / 2;
    ring.position.y = ry;
    group.add(ring);
  }

  const throatMat = new THREE.MeshBasicMaterial({
    color: new THREE.Color(0xffffff),
    transparent: true,
    opacity: 0,
  });
  const throatDisc = new THREE.Mesh(new THREE.CircleGeometry(0.15, 32), throatMat);
  throatDisc.rotation.x = Math.PI / 2;
  throatDisc.position.y = -1.22;
  group.add(throatDisc);

  // ---- 5. Volumetric Animated Exhaust Plume ----
  // Pivot is positioned right at the nozzle exit (y = -1.27) so scale.y never detaches the plume!
  const plumeUniforms = {
    uTime: { value: 0 },
    uThrust: { value: 0 },
    uMotion: { value: 1 },
  };
  const createPlumeCone = (radius, height, isCore) => {
    const geom = new THREE.ConeGeometry(radius, height, 40, 24, true);
    // Flip cone so apex points downward (-Y) and base meets the nozzle exit at local y = 0.
    // Note: ConeGeometry assigns uv.y = 1 at apex (tail tip) and uv.y = 0 at base (nozzle exit).
    geom.rotateX(Math.PI);
    geom.translate(0, -height * 0.5, 0);

    const mat = new THREE.ShaderMaterial({
      uniforms: {
        uTime: plumeUniforms.uTime,
        uThrust: plumeUniforms.uThrust,
        uMotion: plumeUniforms.uMotion,
        uIsCore: { value: isCore ? 1.0 : 0.0 },
      },
      transparent: true,
      depthWrite: false,
      blending: THREE.AdditiveBlending,
      side: THREE.DoubleSide,
      vertexShader: `
        uniform float uTime;
        uniform float uThrust;
        uniform float uMotion;
        varying vec2 vUv;
        varying vec3 vNormalV;
        varying vec3 vViewDir;
        void main() {
          vUv = uv;
          vec3 pos = position;
          // uv.y = 0 at nozzle exit, uv.y = 1 at free exhaust tail tip
          float tipness = uv.y;
          float flutter = sin(pos.y * 16.0 - uTime * 36.0) * 0.026 * tipness * uThrust * uMotion;
          pos.x += flutter;
          pos.z += cos(pos.y * 14.0 - uTime * 31.0) * 0.026 * tipness * uThrust * uMotion;
          vec4 mvPos = modelViewMatrix * vec4(pos, 1.0);
          vNormalV = normalize(normalMatrix * normal);
          vViewDir = normalize(-mvPos.xyz);
          gl_Position = projectionMatrix * mvPos;
        }
      `,
      fragmentShader: `
        uniform float uTime;
        uniform float uThrust;
        uniform float uMotion;
        uniform float uIsCore;
        varying vec2 vUv;
        varying vec3 vNormalV;
        varying vec3 vViewDir;
        void main() {
          // along = 1.0 at nozzle exit, 0.0 at free tail tip
          float along = 1.0 - vUv.y;
          float ndotv = abs(dot(normalize(vNormalV), normalize(vViewDir)));
          float softEdge = pow(ndotv, 1.35);

          // Mach shock diamonds exhausting downward away from the nozzle
          float mach = 0.74 + 0.26 * sin(along * 26.0 + uTime * 28.0 * uMotion);
          float pulse = 0.91 + 0.09 * sin(uTime * 42.0 * uMotion + along * 9.0);

          float fadeTail = smoothstep(0.0, 0.76, along);
          float fadeNozzle = 1.0 - smoothstep(0.90, 1.0, along);

          vec3 colCore = mix(vec3(0.75, 0.90, 1.0), vec3(1.0, 0.99, 0.96), along);
          vec3 colOuter = mix(vec3(1.0, 0.54, 0.16), vec3(0.92, 0.96, 1.0), smoothstep(0.24, 0.92, along));
          vec3 col = mix(colOuter, colCore, uIsCore) * mach * pulse;

          float alpha = clamp(softEdge * fadeTail * fadeNozzle * uThrust * (uIsCore > 0.5 ? 0.94 : 0.62), 0.0, 1.0);
          gl_FragColor = vec4(min(col, vec3(1.0)), alpha);
        }
      `,
    });
    const mesh = new THREE.Mesh(geom, mat);
    mesh.position.y = -1.27;
    mesh.renderOrder = 7;
    return mesh;
  };

  const plumeOuter = createPlumeCone(0.23, 1.85, false);
  const plumeCore = createPlumeCone(0.13, 1.25, true);
  group.add(plumeOuter);
  group.add(plumeCore);

  const engineFlareTex = createRadialGlowTexture([
    [0.0, 'rgba(255, 255, 255, 1.0)'],
    [0.2, 'rgba(225, 240, 255, 0.82)'],
    [0.5, 'rgba(255, 195, 115, 0.28)'],
    [1.0, 'rgba(255, 140, 60, 0.0)'],
  ]);
  const engineFlare = new THREE.Sprite(
    new THREE.SpriteMaterial({
      map: engineFlareTex,
      transparent: true,
      opacity: 0,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    })
  );
  engineFlare.position.set(0, -1.34, 0.04);
  engineFlare.scale.set(1.2, 1.2, 1);
  engineFlare.renderOrder = 8;
  group.add(engineFlare);

  const engineLight = new THREE.PointLight(0xffdfb0, 0, 4.5, 1.8);
  engineLight.position.set(0, -1.52, 0.25);
  group.add(engineLight);

  const noseTipAnchor = new THREE.Object3D();
  noseTipAnchor.position.set(0, 1.57, 0);
  group.add(noseTipAnchor);

  const nozzleAnchor = new THREE.Object3D();
  nozzleAnchor.position.set(0, -1.32, 0);
  group.add(nozzleAnchor);

  const baseHullColor = new THREE.Color(0xffffff);
  const baseFinColor = new THREE.Color(0x272d38);
  const baseNozzleColor = new THREE.Color(0x2d313a);
  const baseBezelColor = new THREE.Color(0xcbd3df);
  const baseLensColor = new THREE.Color(0x0c1b2e);

  function setState({ reveal, thrust, time, motionScale = 1 }) {
    group.visible = reveal > 0.002;
    if (!group.visible) return;

    const r = THREE.MathUtils.clamp(reveal, 0, 1);
    hullMat.color.copy(baseHullColor).multiplyScalar(r);
    hullMat.envMapIntensity = 1.75 * r;
    hullMat.clearcoat = 0.42 * r;
    hullMat.specularIntensity = r;
    finMat.color.copy(baseFinColor).multiplyScalar(r);
    finMat.envMapIntensity = 1.85 * r;
    nozzleMat.color.copy(baseNozzleColor).multiplyScalar(r);
    nozzleMat.envMapIntensity = 1.7 * r;
    bezelMat.color.copy(baseBezelColor).multiplyScalar(r);
    bezelMat.envMapIntensity = 2.0 * r;
    lensMat.color.copy(baseLensColor).multiplyScalar(r);
    lensMat.envMapIntensity = 2.4 * r;
    lensMat.clearcoat = r;
    lensMat.specularIntensity = r;
    lensMat.emissiveIntensity = 0.45 * r;

    const t = THREE.MathUtils.clamp(thrust, 0, 1.25);
    plumeUniforms.uTime.value = time;
    plumeUniforms.uThrust.value = t * r;
    plumeUniforms.uMotion.value = motionScale;

    const lengthScale = 0.25 + 0.95 * t;
    const widthScale = 0.65 + 0.4 * Math.min(t, 1);
    plumeOuter.scale.set(widthScale, lengthScale, widthScale);
    plumeCore.scale.set(widthScale, lengthScale * 0.92, widthScale);

    throatMat.opacity = Math.min(1, t * 1.15) * r;
    engineFlare.material.opacity = Math.min(1, t * 0.88) * r;
    const fSize = 0.65 + t * 1.15 + Math.sin(time * 28) * 0.05 * t * motionScale;
    engineFlare.scale.set(fSize, fSize, 1);

    engineLight.intensity = t * 8.5 * r;
  }

  return { group, noseTipAnchor, nozzleAnchor, setState };
}
