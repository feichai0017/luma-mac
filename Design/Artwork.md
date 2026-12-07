# 栖光的主视觉

主视觉随项目保存在 `Sources/DailyMac/Resources/Art.png`。画面为本项目原创生成，使用内置 imagegen。生成提示如下。

> Use case: stylized-concept. Create a wide landscape 1536x1024 hero illustration for a high-end native Mac utility, intended to be cropped wide. An original and extremely tactile illuminated sculpture of a broad pearlescent glass ribbon folded into a flowing, interlocking three-dimensional loop like an aurora, delicate layered polished edges, graceful wind-swept shape. It floats in indigo dusk above a barely visible sculpted ground, soft elliptical shadow and lavender glow at the base. Main subject centered around x=66%, y=51%, entirely between y=18% and 82%. Left 35% intentionally quiet with a smooth deep midnight indigo field. Cool lavender, periwinkle blue, celadon reflective glints, a hint of warm peach in refracted edges. Confident studio product lighting, editorial Apple-like 3D industrial art, beautiful material, close and dimensional, a single focal object, camera at shallow three-quarter angle. No text, no logos, no UI, no people, no computer, no stars, no decorative confetti. Crisp surfaces with velvety darkness around the object.

图标由 `Design/MakeIcon.swift` 独立绘制，打包时使用 `Design/Luma.icns`。

AI 工作区使用项目原创生成的烟水晶与青瓷色玻璃堆叠主视觉，原图由 imagegen 生成。发布包收录缩放后的 AgentStudio.jpg，主窗口按需加载一次。
