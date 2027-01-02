"""Offline negative controls for the sustained-tone regression check."""
import importlib.util
from pathlib import Path
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np

from ComparePhrasing import check_brushes, compare, regressions, ringing, tonal_change


class PhrasingGate(unittest.TestCase):
    def test_pedal_trial_preserves_every_controller_and_key_edge(self):
        before=[[0,127],[44100,0]]
        keys=np.zeros((3,12))
        keys[:,[5,7]]=[.2,.5]
        keys[0,3]=1
        def insert(t):
            return [before[0],[round(44100*t),58],[round(44100*(t+.02)),48],
                    [round(44100*(t+.065)),58],[round(44100*(t+.085)),127],before[1]]
        good=insert(.22)
        self.assertEqual(check_brushes(before,good,keys),[(9702,44100)])
        self.assertEqual(check_brushes(before,good,keys[1:],solo=True),[(9702,44100)])
        with self.assertRaises(ValueError):
            check_brushes(before,good,keys[1:])
        for bad in (insert(.18),insert(.46),good[:-1],good[1:],good[:-1]+[[44200,0]],
                    good[:2]+[[11111,10]]+good[3:],good[:3]+[good[2]]+good[3:],
                    good[:-1]+insert(.24)[1:],
                    [good[0],[9702,0],*good[2:]],good[:3]+[good[-1]]):
            with self.assertRaises(ValueError):
                check_brushes(before,bad,keys)

    def test_pedal_trial_checks_the_entire_remaining_bass(self):
        from ComparePhrasing import brush_growth
        t=np.arange(4*44100)/44100
        a=np.repeat((.06*np.sin(2*np.pi*110*t))[:,None],2,axis=1)
        b=a.copy()
        b[t>2]*=1.5
        self.assertGreater(brush_growth([(11025,132300)],a,b)[0],1.5)
        self.assertEqual(brush_growth([(11025,44100)],a,b),[0,0])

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

    def test_resonance_between_attack_and_release(self):
        starts=np.r_[np.arange(41)*.125,6,7.625]
        events=np.zeros((len(starts),12))
        events[:,0]=np.arange(len(starts))
        events[:,1]=69
        events[(starts==5)|(starts==6),1]=64
        events[:,4]=events[:,5]=starts
        events[:,6]=events[:,7]=np.r_[starts[1:],7.75]
        report=dict(melody=0,pedal=[[0,127],[round(7.5*44100),0]])
        t=np.arange(8*44100)/44100
        def tone(hz):
            return np.sin(2*np.pi*hz*t)
        age=t-starts[np.searchsorted(starts,t,side="right")-1]
        music=(.26*tone(440)+.15*tone(264)+.055*tone(2440))*(.85+.25*np.sin(t*1.7))
        music*=.75+.25*np.exp(-15*age)
        accompaniment=np.arange(6.25,7.51,.25)
        for onset in accompaniment:
            elapsed=t-onset
            music+=.03*tone(880)*np.exp(-20*np.maximum(0,elapsed))*((elapsed>=0)&(elapsed<.18))
        attacks=np.vstack((events[:,[5,1]],[(onset,81) for onset in accompaniment]))
        fade=(t>=6)*np.exp(-.42*np.maximum(t-6,0))
        def chord(gain=1,loss=0,growth=0,length=.95,low=.02):
            # The mask leaves the attack and last 35 ms intact.
            mask=np.clip(np.minimum(t-6.3,6.3+length-t)*20,0,1)
            previous=((t>=5)&(t<6))*np.exp(-.42*(t-5))
            tail=.045*tone(672)*(previous+fade*gain*(1-mask*loss))+tone(112)*(low+mask*growth)
            return np.column_stack((music+tail,music-tail)).astype("f")
        base=chord()
        def check(pcm,reference=base):
            with patch("ComparePhrasing.load",side_effect=[(report,events,x) for x in (reference,pcm)]):
                row=compare(None,None,"take.json")
            row.update(tonal_change(reference,pcm,attacks))
            return row
        # A softer note from its onset keeps the same relative decay.
        for good in (base,base*.5,chord(gain=.4),chord(loss=.9,growth=.02,length=.1)):
            self.assertEqual(regressions(check(good),True),[])
        for pcm,key,hz in ((chord(loss=.6),"tailLoss",672),(chord(growth=.016),"bassBuildup",112)):
            with self.subTest(key=key):
                row=check(pcm)
                self.assertEqual(regressions(row),[])
                self.assertTrue(regressions(row,True))
                issue=row.pop(key)
                self.assertAlmostEqual(issue["frequencyHz"],hz,delta=4)
                self.assertTrue(6.3<=issue["start"]<=6.6)
                self.assertEqual(regressions(row,True),[])
        for low in (0,.002,.01):
            row=check(chord(low=low,growth=.036-low),chord(low=low))
            self.assertTrue(row["bassBuildup"])
            self.assertTrue(regressions(row,True))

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
