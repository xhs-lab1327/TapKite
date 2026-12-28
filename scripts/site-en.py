# 从中文页 site/index.html 生成英文页 site/en.html：改完中文页重跑一次，有句子对不上会直接报错。
#   python3 scripts/site-en.py
import os,re
D=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','site','');h=open(D+'index.html').read()
R=[('lang="zh-CN"','lang="en"'),('<title>TapKite：按住，说一句，它去办</title>','<title>TapKite: Hold it, say it, done</title>'),
('TapKite 是一个开源的 Mac 小工具：按住屏幕上的东西，说一句，它就去办。','TapKite is an open-source Mac app. Hold anything on your screen, say what you want, and it gets done.'),
('<a class="lang" href="en.html" lang="en">English</a>','<a class="lang" href="index.html" lang="zh-CN">中文</a>'),
('<b>按住</b><span>随便哪里，按住别松</span>','<b>Hold</b><span>Anywhere. Don’t let go.</span>'),
('按住屏幕上的东西，说一句，它就去办。','Hold anything on your screen. Say it. Done.'),
('在 GitHub 上看代码','View on GitHub'),('自己装一个','Build it yourself'),('小红书 Lab1327 Tech 开源的 Mac 小工具','An open-source Mac app by Xiaohongshu Lab1327 Tech'),
('一句气话<br>秒变人话','Vent first.<br>Send nice.'),('两指按住输入框，说「改得礼貌一点」，字就在原地改好。说一声「撤销」，气话还在。','Hold a text field with two fingers and say “make it polite.” Your words change right where they are. Say “undo” and the rant is back.'),
('输入框里的「又改需求？能不能一次说清楚！」，说一句「改得礼貌一点」后，变成「收到！想一次改到位，方便先把需求对齐一下吗？」','An angry reply in a text field turns polite after saying “make it polite”'),
('</i>回复<','</i>Reply<'),('收件人<b>产品同事','To<b>Product team'),('主题<b>第 7 版需求','Subject<b>Requirements, v7'),
('又改需求？|能不能一次说清楚！','Changed AGAIN?|Can you decide for once!'),('收到！想一次改到位，方便先把需求对齐一下吗？','Got it! Could we align on the details first, so I get it right in one go?'),('>改得礼貌一点<','>Make it polite<'),
('群聊 99+ 条<br>只看要你办的','99+ messages.<br>Just your part.'),('按住群聊，问一句「有什么要我干的」。点到你的都挑出来，挨个点一下，它就同时去办。','Hold the group chat and ask “anything for me?” It picks out what people need from you. Click them all, and it works on them at once.'),
('群聊有 99+ 条新消息，问一句「有什么要我干的」，得到一张卡片：订周六的位子、发上次爬山的照片、带伞；三件都点一下，它就同时去办','A busy group chat becomes a card with three things for you after asking “anything for me?” Click all three and it works on them at once'),
('周末去哪儿（12）','Weekend plans (12)'),('12 条新消息','12 new'),('>有什么要我干的？<','>Anything for me?<'),
('它出方案<br>你拍板','It proposes.<br>You decide.'),('不方便说话就打字：选中报错，连按两下左 <span class="k">⌘</span>。它把修法摆出来，你点一个，它改完再跑一遍测试。','Can’t talk? Type. Select the error and double-tap the left <span class="k">⌘</span>. It lays out the fixes, you pick one, and it makes the change and reruns the tests.'),
('选中终端里的报错问怎么修，得到两种修法，点「就这么修」后显示修好了，测试全部通过','Ask how to fix a terminal error, pick one of two fixes, and the fix is made with all tests passing'),
('</i>终端<','</i>Terminal<'),('正在上传 12 个文件…','Uploading 12 files…'),('Error: 上传失败','Error: upload failed'),('已上传 7 / 12，任务中断','7 of 12 uploaded, stopped'),
('按住窗口<br>它就听你的','Hold a window.<br>It listens.'),('「靠左」「靠右」「打开日历」，还有按住输入框说话打字。这些小事不经过 AI，说完就动。','“Left.” “Right.” “Open Calendar.” Or hold a text field and dictate. Small things like these skip the AI, so they happen right away.'),
('按住一个窗口说「靠左」，它贴到左边；按住另一个说「靠右」，它贴到右边','Hold one window and say “left” and it snaps left; hold another, say “right,” and it snaps right'),
('</i>本周<','</i>This week<'),('>周四<','>Thursday<'),('>对齐需求<s>','>Align on scope<s>'),('>午饭<s>','>Lunch<s>'),('>又对齐需求<s>','>Align again<s>'),('>放风筝<s>','>Fly a kite<s>'),
('</i>旅行清单<','</i>Packing list<'),('>去看海<','>To the sea<'),('订好车票','Book the train'),('带上风筝','Pack the kite'),('相机充电','Charge camera'),('看天气','Check weather'),('给猫留粮','Feed the cat'),('>靠左<','>Left<'),('>靠右<','>Right<'),
('你睡了<br>它去梦游','You sleep.<br>It sleepwalks.'),('半夜四点以后，等 Mac 闲下来，它让 AI 把白天的对话理成日报，顺手记住你的习惯。醒来就能看，不想要随时能关。','After 4 AM, once your Mac is idle, it has AI turn the day’s chats into a daily report and picks up how you like things done. It’s there when you wake up. Turn it off anytime.'),
('半夜四点，光标自己走动，把散落的对话收拢，早上变成一份日报和两条记忆','At 4 AM the cursor wanders around on its own, gathers scattered chats, and by morning there is a daily report and two memories'),
('>改得礼貌一点</div><div class="fr"','>Make it polite</div><div class="fr"'),('>有什么要我干的？</div><div class="fr"','>Anything for me?</div><div class="fr"'),('这个报错，怎么修？','How do I fix this?'),('第 7 版需求等确认','v7 awaits sign-off'),('就这么修</div>','Fix it this way</div>'),
('</i>日报<','</i>Daily report<'),('>昨天<','>Yesterday<'),('办完 3 件<s>上传重试、每月销量图、周六订位','3 things done<s>Upload retry, sales chart, Saturday table'),('还有 1 件没办完<s>等产品确认第 7 版需求','1 still open<s>Waiting for sign-off on v7'),
('<s>记住了</s>回复要礼貌一点','<s>Noted</s>Keep replies polite'),('<s>记住了</s>对比用条形图','<s>Noted</s>Prefer bar charts'),
('还会这些','A few more tricks'),('尊敬的明先生','Dear Mr. Maxwell'),('叫我阿明就行','Just call me Max'),('>记住了<','>Noted<'),('纠正一次，它就记住','Correct it once. It remembers.'),('每条记忆都能看来源，也能删。','See where every memory came from, or delete it.'),
('每天 09:00','Every day, 9:00'),('看看有没有新 issue','Check for new issues'),('看过了，新增 2 个','Checked: 2 new'),('到点了，它自己去办','Right on time, on its own'),('说一句「每天早上九点看看」，确认一下就行。','Say “check every morning at nine,” confirm, and that’s it.'),
('已带上 2 处','2 spots added'),('指一处，再指一处','Point here. And there.'),('按 <span class="k">⌘⇧P</span>，屏幕上别的东西也能带上一起问。','Press <span class="k">⌘⇧P</span> to bring other things on screen into the same question.'),
('开会就打字','In a meeting? Type.'),('连按两下左 <span class="k">⌘</span>，不用出声。','Double-tap the left <span class="k">⌘</span>. No talking needed.'),('iPad 上直接用手','Fingers on your iPad'),('随航时手指按住就行，需要 macOS 27 和 iPadOS 27。','Just hold with a finger in Sidecar. Needs macOS 27 and iPadOS 27.'),
('blob/main/docs/guide.md','blob/main/README.en.md'),('用法、隐私和怎么关，都在使用说明里 →','How to use it, privacy, and how to turn things off →'),
('你忙你的<br>它办它的','Keep working.<br>So does it.'),('交给它的事会收到右上角，自己往下办。变成琥珀色，是要你拿个主意；打上绿勾，就是办完了。','Tasks tuck into the top-right corner and keep going on their own. Amber means it needs your call. A green check means it’s done.'),
('你在写周报，三件事收到右上角同时在办；其中一件变成琥珀色等你选时间，选完继续办，办完打上绿勾','While you write a weekly update, three tasks run in the top-right corner. One turns amber so you can pick a time, then finishes with a green check'),
('</i>周报<','</i>Weekly update<'),('这周做了什么','This week'),('第 7 版需求定下来了，上传失败的问题也修好了。下周先做英文界面，再约大家对进度。','Requirements v7 are final, and the upload failures are fixed. Next week: the English interface first, then a progress check with everyone.'),
('找爬山的照片','Find the hike photos'),('在翻「下载」里的图片…','Going through Downloads…'),('画每月销量图','Chart monthly sales'),('在算每月卖出多少…','Adding up each month…'),('订周六的位子','Book Saturday dinner'),('在看哪几个时间有位…','Checking open times…'),('还有 1 件要你拍板','1 decision for you'),('正在订 18:00 的大桌…','Booking the 6:00 PM table…'),('完成了 · 点开看','Done · Open to see'),
('按一下，就开干','One press. Off it goes.'),('>复制<','>Copy<')]
R.sort(key=lambda r:-len(r[0])) 
for a,b in R:
    assert a in h,a
    h=h.replace(a,b)
for n in['chat','chatbusy','choice','busy','done','input','seat']:h=h.replace(f'assets/{n}.webp',f'assets/en/{n}.webp')
left=[x for x in re.findall('[\u4e00-\u9fff「」，。：]+',h) if x!='中文'];assert not left,left
open(D+'en.html','w').write(h)
