(function () {
  'use strict';

  const brigades = [
    { name: 'Iskra', motto: 'the Spark', color: '#e2553d', dark: '#7a2718' },
    { name: 'Zorya', motto: 'the Dawn', color: '#f09a2e', dark: '#7f4a0c' },
    { name: 'Kolos', motto: 'the Wheat Ear', color: '#ead24a', dark: '#7a6a14' },
    { name: 'Dnipro', motto: 'the River', color: '#4a8fe6', dark: '#1c3f78' },
    { name: 'Sputnik', motto: 'the Companion', color: '#52d2d6', dark: '#1a6468' },
    { name: 'Romashka', motto: 'the Chamomile', color: '#f1ecdc', dark: '#77735f' },
    { name: 'Polissya', motto: 'the Woodland', color: '#b274ea', dark: '#52267a' },
    { name: 'Mayak', motto: 'the Lighthouse', color: '#f272ac', dark: '#7c2450' }
  ];

  const tiers = [
    { name: 'Common', color: '#c2c0ae', reward: 1 },
    { name: 'Uncommon', color: '#86cf6c', reward: 5 },
    { name: 'Rare', color: '#5eaaf2', reward: 25 },
    { name: 'Remarkable', color: '#c486f4', reward: 100 },
    { name: 'Sensational', color: '#f4b23e', reward: 1000 },
    { name: 'Unclassified', color: '#ff5c48', reward: 10000 }
  ];

  const specimens = [
    ['Rusty Dandelion', 'Twin-Stem Plantain', 'Pale Wormwood', 'Curled Nettle', 'Giant Burdock Leaf', 'Grey Clover', 'Brittle Horsetail', 'Ash Moss'],
    ['Red Pine Needle Cluster', 'Six-Petal Chamomile', 'Spiral Fern', 'Glassy Birch Bark', 'Swollen Acorn', 'Black Sunflower Head'],
    ['Albino Swallow', 'Two-Tailed Field Mouse', 'Translucent Pike Scale', 'Oversized Stag Beetle', 'Luminous Mushroom'],
    ['Three-Eyed Catfish Skull', 'Featherless Stork', 'Blue-Furred Hare', 'Fused Boar Tusks'],
    ['Elk Antler in Leaf', 'Glowing Wolf Fang', 'Two-Headed Viper'],
    ['Object No. 0: the Humming Root', 'Object X: the Glass Heart']
  ];

  const tierBase = [];
  let total = 0;
  for (let i = 0; i < specimens.length; i++) {
    tierBase.push(total);
    total += specimens[i].length;
  }

  const titles = [
    { at: 0, name: 'Student' },
    { at: 4, name: 'Laborant' },
    { at: 8, name: 'Aspirant' },
    { at: 13, name: 'Junior Researcher' },
    { at: 18, name: 'Senior Researcher' },
    { at: 22, name: 'Docent' },
    { at: 25, name: 'Professor' },
    { at: 28, name: 'Academician' }
  ];

  const gear = [
    { name: 'Field jacket', short: 'Jacket', price: 0, rate: 6, effect: 'Standard issue. Full dose.' },
    { name: 'Petal respirator', short: 'Respirator', price: 1000, rate: 5, effect: 'Dose rises a sixth slower near the mutant.' },
    { name: 'Lead apron', short: 'Lead apron', price: 4000, rate: 4, effect: 'Dose rises a third slower near the mutant.' },
    { name: 'Dosimetry suit', short: 'Dosimetry suit', price: 15000, rate: 3, effect: 'Dose rises half as fast near the mutant.' }
  ];

  const notices = {
    1: 'Not enough stamps.',
    2: 'That gear is not available to you yet.',
    3: 'You are not sick, comrade.',
    4: 'One message every two seconds.'
  };

  const mutants = ['Bristleback Boar', 'Pale Elk', 'Root Tangle', 'Marsh Lantern', 'Hollow Stork', 'Rust Hound', 'Velvet Catfish', 'Thornback Hare', 'Moss Ox', 'Glass Heron'];

  const siteAxis = [500, 3500, 6500, 9500];
  const siteNames = [
    'Vovcha Balka', 'Sukhyi Yar', 'Bila Luka', 'Kamianyi Brid',
    'Chorna Vilkha', 'Staryi Rynok', 'Tykhe Pole', 'Zhuravlyna Hat',
    'Rudyi Kut', 'Mokryi Luh', 'Dovha Nyva', 'Vedmezha Nora',
    'Pusta Hreblia', 'Solonets', 'Lysa Kopytsia', 'Kryva Verba'
  ];
  const sites = siteNames.map((name, i) => ({ name, no: i + 1, x: siteAxis[i % 4], y: siteAxis[i >> 2], half: 50 }));

  const rules = {
    world: 10000,
    speed: 100,
    tickMs: 50,
    view: 150,
    radius: 200,
    doseMax: 10000,
    doseFall: 2,
    doseFallSick: 6,
    doseSick: 8000,
    doseRecover: 2500,
    sickTicks: 300,
    cureCost: 150,
    cureDose: 2000,
    period: 1200,
    useMs: 1000,
    chatMs: 2000,
    chatSlack: 150,
    chatBytes: 80,
    freshRange: 200,
    staleRange: 1400,
    payoutStep: 20,
    keepStep: 24,
    keepOutside: 70,
    topTier: 3,
    zoneTier: 5,
    degradedTier: 2
  };

  function rangeSpan(d) {
    return Math.min(Math.max(Math.floor(d), rules.freshRange), rules.staleRange) - rules.freshRange;
  }

  function payoutAt(d) {
    return 100 - Math.floor(rangeSpan(d) / rules.payoutStep);
  }

  function squared(dx, dy) {
    const x = Math.fround(dx);
    const y = Math.fround(dy);
    return Math.fround(Math.fround(x * x) + Math.fround(y * y));
  }

  function inZone(dx, dy) {
    const r = Math.fround(rules.radius);
    return squared(dx, dy) <= Math.fround(r * r);
  }

  function rangeTo(dx, dy) {
    return Math.floor(Math.fround(Math.sqrt(squared(dx, dy))));
  }

  function keepAt(d, inside) {
    return inside ? 100 : rules.keepOutside - Math.floor(rangeSpan(d) / rules.keepStep);
  }

  function yieldAt(dx, dy) {
    const d = rangeTo(dx, dy);
    const inside = inZone(dx, dy);
    return { inside, pay: payoutAt(d), keep: keepAt(d, inside) };
  }

  function popcount(v) {
    let n = 0;
    v = v >>> 0;
    while (v) {
      n += v & 1;
      v >>>= 1;
    }
    return n;
  }

  function titleFor(count) {
    let t = titles[0];
    for (const x of titles) if (count >= x.at) t = x;
    return t;
  }

  function nextTitle(count) {
    for (const x of titles) if (x.at > count) return x;
    return null;
  }

  function bookIndex(tier, specimen) {
    return tierBase[tier] + specimen;
  }

  function specimenName(tier, specimen) {
    const row = specimens[tier];
    if (!row) return 'Unknown sample';
    return row[specimen] || 'Unknown sample';
  }

  window.Subota = window.Subota || {};
  window.Subota.data = { brigades, tiers, specimens, tierBase, total, titles, gear, notices, mutants, sites, rules, payoutAt, keepAt, inZone, rangeTo, yieldAt, popcount, titleFor, nextTitle, bookIndex, specimenName };
})();
