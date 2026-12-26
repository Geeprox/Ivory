// Exercise the shipping local HTML and audio files with an ephemeral Chromium profile.
const {chromium}=require("playwright")
const {pathToFileURL}=require("node:url")
const assert=require("node:assert/strict")
const path=require("node:path")
const fs=require("node:fs")
;(async()=>{
 const browser=await chromium.launch({headless:true,args:["--mute-audio"]})
 try{
   const page=await browser.newPage()
   const failures=[]
   page.on("pageerror",e=>failures.push(e.message))
   page.on("request",r=>{if(!r.url().startsWith("file:"))failures.push("External request")})
   await page.goto(pathToFileURL(path.resolve("Lessons/钢琴试听室.html")).href)
   for(let track=0;track<4;track++){
     const size=track%2?{width:390,height:810}:{width:1100,height:850}
     await page.setViewportSize(size)
     await page.locator("nav button").nth(track).click()
     const len=track===3?7:16,count=track===3?2:3
     await page.waitForFunction(n=>Math.abs(document.querySelector('audio').duration-n)<.1,len*count,{timeout:5000})
     assert.equal(await page.evaluate(()=>document.body.scrollWidth<=innerWidth),true)
     assert.ok(fs.existsSync(path.resolve("Lessons",await page.locator("#full").getAttribute("href"))))
     await page.locator("#play").click()
     await page.waitForFunction(()=>Number(document.querySelector("input").value)>.3,null,{timeout:5000})
     await page.keyboard.press("Space")
     const current=()=>page.locator("audio").evaluate(el=>el.currentTime)
     const a=await current()
     for(let j=1;j<count;j++){
       if(j===1)await page.locator(".take").nth(j).click()
       else await page.keyboard.press("c")
       assert.ok(Math.abs((await current())-j*len-a)<.15)
     }
     await page.locator("#again").click()
     await page.waitForFunction(t=>Math.abs(document.querySelector("audio").currentTime-t)<.25,(count-1)*len,{timeout:3500})
     await page.keyboard.press("a")
     await page.waitForFunction(()=>{const a=document.querySelector("audio");return a.currentTime<1 && !a.paused},null,{timeout:3000})
     assert.equal(await page.locator("#status").textContent(),"")
     console.log(await page.locator("h1").textContent(),count,"takes OK")
   }
   assert.deepEqual(failures,[])
 } finally {await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1})
