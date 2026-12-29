"""Offline negative controls for the sustained-tone regression check."""
import unittest

import numpy as np

from ComparePhrasing import regressions, ringing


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

    def test_strict_checks_are_independent(self):
        levels=dict(peak=.7,meanAttackChangeDB=1,p90AttackChangeDB=2,p98AttackChangeDB=3,
                    repeatPairs=0,joinedPairs=0,heldPairs=0,eightSecondContrastDB=6)
        row=dict(pairs=60,before=levels,after=levels,samePerformance=True,
                 newLargeJumps=0,lostTails=0,maximumDeviationFromScoreMS=0)
        self.assertEqual(regressions(row,True),[])
        for fault in (dict(newLargeJumps=1),dict(lostTails=1),dict(samePerformance=False),
                      dict(sustainedPeakChangeDB={"treble":1.5})):
            with self.subTest(fault=fault):
                self.assertTrue(regressions({**row,**fault},True))


if __name__=="__main__":
    unittest.main()
