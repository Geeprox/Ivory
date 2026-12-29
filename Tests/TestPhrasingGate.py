"""Offline negative controls for the sustained-tone regression check."""
import importlib.util
from pathlib import Path
import sys
from types import SimpleNamespace
import unittest

import numpy as np

from ComparePhrasing import regressions, ringing, tonal_change


class PhrasingGate(unittest.TestCase):
    def test_sustained_note_across_analysis_blocks(self):
        pcm=np.random.default_rng(57).normal(scale=.035,size=(145*4410,2)).astype("f")
        baseline=ringing(pcm)
        np.testing.assert_allclose(ringing(pcm*.33),baseline,atol=.01)
        for band,hz in enumerate([264,700,1405]):
            with self.subTest(hz=hz):
                test=pcm.copy()
                t=np.arange(53000)/44100
                # Opposite channel phases would disappear in a mono sum.
                test[125*4410:125*4410+len(t)]+=.04*np.sin(2*np.pi*hz*t)[:,None]*[1,-1]
                delta=ringing(test)-baseline
                self.assertEqual(np.argmax(delta),band)
                self.assertGreater(delta[band],1)
        with self.assertRaises(ValueError):
            ringing(pcm*0)

    def test_local_ring_hidden_by_louder_passage_and_loss_of_body(self):
        t=np.arange(44100*6)/44100
        def pressure(bass, extra=0):
            x=bass*np.sin(2*np.pi*130*t)+.4*np.sin(2*np.pi*640*t)
            x+=(.4+(t<2)*1.5+(t>4)*extra)*np.sin(2*np.pi*3010*t)
            return np.column_stack((x,-x)).astype("f")
        base=pressure(1)
        louder=tonal_change(base,base*.37)
        self.assertLess(abs(louder["bodyChangeDB"]),.001)
        self.assertLess(abs(louder["brightnessChangeDB"]),.001)
        self.assertLess(louder["localPeakChange"]["treble"]["increaseDB"],.001)
        local=tonal_change(base,pressure(1,.5))
        self.assertLess(local["sustainedPeakChangeDB"]["treble"],0)
        self.assertGreater(local["localPeakChange"]["treble"]["increaseDB"],1.5)
        self.assertGreaterEqual(local["localPeakChange"]["treble"]["start"],3.9)
        thin=tonal_change(base,pressure(.7))
        self.assertLess(thin["bodyChangeDB"],-.5)
        self.assertGreater(thin["brightnessChangeDB"],.5)
        # One dropout must not look like a full second of excess energy.
        dip=base.copy()
        dip[3*44100:3*44100+4410]*=.1
        self.assertLess(tonal_change(dip,base)["localPeakChange"]["treble"]["increaseDB"],.1)

    @unittest.skipUnless(importlib.util.find_spec("mido"),"requires the MIDI importer")
    def test_incomplete_pedal_stream(self):
        sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Resources"))
        try:
            from Harmony import pedals
        finally:
            sys.path.pop(0)
        def process(events):
            return pedals(SimpleNamespace(damper=events),0,282)
        self.assertEqual(process([(0,True),(.2,True)]),[])
        self.assertEqual(process([(280,True)]),[(280,True),(282,False)])
        explicit=[(0,True),(270,False)]
        self.assertEqual(process(explicit),explicit)
        self.assertEqual(process(explicit+[(280,True)]),explicit+[(280,True),(282,False)])

    def test_strict_checks_are_independent(self):
        levels=dict(peak=.7,meanAttackChangeDB=1,p90AttackChangeDB=2,p98AttackChangeDB=3,
                    repeatPairs=0,joinedPairs=0,heldPairs=0,eightSecondContrastDB=6)
        row=dict(pairs=60,before=levels,after=levels,samePerformance=True,
                 newLargeJumps=0,lostTails=0,maximumDeviationFromScoreMS=0)
        self.assertEqual(regressions(row,True),[])
        for fault in (dict(newLargeJumps=1),dict(lostTails=1),dict(samePerformance=False),
                      dict(bodyChangeDB=-.6),dict(brightnessChangeDB=.65),dict(brightnessChangeDB=-1.7),
                      dict(localPeakChange={"bass":dict(increaseDB=2.3,start=12.2)}),
                      dict(sustainedPeakChangeDB={"treble":1.5})):
            with self.subTest(fault=fault):
                self.assertTrue(regressions({**row,**fault},True))


if __name__=="__main__":
    unittest.main()
