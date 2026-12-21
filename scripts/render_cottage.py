"""Run from the project root using blender -b -t 3 -P scripts/render_cottage.py."""
import bpy, math, os
from mathutils import Vector
from math import sin, cos, pi
b=bpy
b.ops.wm.read_factory_settings(use_empty=True)
s=b.context.scene
s.render.engine="CYCLES"
s.cycles.samples=24
s.cycles.max_bounces=3
s.cycles.use_denoising=False
s.render.film_transparent=True
s.render.resolution_x=s.render.resolution_y=512
s.render.resolution_percentage=100
s.view_settings.view_transform="Standard"
s.world=b.data.worlds.new("soft")
s.world.color=(.52,.54,.61)
root=os.path.abspath("LevelTales/ReadAlongMedia/Cottage/v2")
b.ops.object.camera_add(location=(0,-14,2.55))
cam=b.context.object
cam.rotation_euler=(Vector((0,0,2.55))-cam.location).to_track_quat('-Z','Y').to_euler()
cam.data.type='ORTHO'
cam.data.ortho_scale=5.15
s.camera=cam
for x,y,z,w in [(-4,-5,7,480),(3,1,6,280)]:
 b.ops.object.light_add(type='AREA',location=(x,y,z))
 o=b.context.object
 o.rotation_euler=(Vector((0,0,2))-o.location).to_track_quat('-Z','Y').to_euler()
 o.data.energy=w
 o.data.shape='DISK'
 o.data.size=4
mint='2ba684';gold='ffb128';red='f36956';blue='428bd0';ink='391d27';cream='fff4cf';white='fffaf1';pink='ff817a';purple='9d77dd'
mats={}
def ball(x,z,w,h,c,y=0,d=None,r=0):
 b.ops.mesh.primitive_uv_sphere_add(segments=36,ring_count=22,location=(x,y,z))
 o=b.context.object
 o.scale=(w,d if d else w,h)
 o.rotation_euler.y=r
 if c not in mats:
  mat=b.data.materials.new(c)
  mat.diffuse_color=tuple((int(c[i:i+2],16)/255)**2.2 for i in (0,2,4))+(1,)
  mat.roughness=.78
  mats[c]=mat
 o.data.materials.append(mats[c])
 for f in o.data.polygons:f.use_smooth=True
def smile(x,z,y,w):
 for i in range(13):
  a=pi*i/12
  ball(x+w*cos(a),z-w*.55*sin(a),w*.16,w*.16,ink,y)
def eye(x,z,y,w):
 ball(x,z,w,w*1.29,ink,y)
 ball(x-w*.3,z+w*.42,w*.29,w*.32,white,y-w*.91)
def star(x,z,y,w,c=gold):
 for i in range(5):
  a=2*pi*i/5
  ball(x+.39*w*sin(a),z+.39*w*cos(a),.31*w,.63*w,c,y,.28*w,a)
 ball(x,z,w*.52,w*.52,c,y)
def render(name):
 s.render.filepath=root+'/'+name+'.png'
 b.ops.render.render(write_still=True)
 for o in list(s.objects):
  if o.type=='MESH': b.data.objects.remove(o,do_unlink=True)
def kid(n):
 skin=['ffcd9e','ffceaa','e8a36e'][n]
 hair=['29202a','351e24','261d26'][n]
 shirt=['229486','e45045','4372a1'][n]
 trim=['ffc858','ffdf91','a6e3cb'][n]
 for t in (-1,1):
  ball(.32*t,.72,.25,.48,'263952')
  ball(.34*t,.34,.332,.17,cream,-.14,.41)
  ball(.34*t,.43,.32,.19,shirt,-.15,.4)
  ball(.34*t,.48,.16,.038,trim,-.54,.04)
  ball(.8*t,1.49,.24,.432,shirt,0,.28,-.47*t)
  ball(.94*t,1.16,.194,.201,skin,-.04)
  ball(.91*t,1.31,.23,.085,trim,-.03,.29,-.46*t)
  ball(1.08*t,2.69,.209,.24,skin)
  ball(1.13*t,2.68,.091,.12,'f49475',-.188,.03)
 ball(0,1.43,.74,.76,shirt,0,.55)
 for t in [-1,1]:
  ball(.194*t,1.82,.125,.349,trim,-.477,.089,t*.94)
 for z in [1.42,1.18]:
  ball(0,z,.174,.026,trim,-.567,.04)
  for t in [-1,1]:ball(t*.116,z,.05,.05,cream,-.59)
 ball(0,3.09,1.237,1.12,hair,.12,1.03)
 ball(0,2.86,1.156,1.03,skin,-.18,1)
 for t in (-1,1):
  if n==1:
   ball(t*.984,3.914,.4,.415,hair,.12)
   ball(t*.96,3.734,.375,.105,shirt,-.07,.37,t*.4)
   for j in range(5):
    a=2*pi*j/5
    ball(t*.984+.104*cos(a),3.72+.104*sin(a),.082,.084,cream,-.54)
   ball(t*.984,3.72,.081,.081,gold,-.66)
  if n==2:ball(t*.976,2.94,.34,.657,hair,.04,.46,-t*.15)
  ball(t*.704,2.586,.19,.099,'ff8b7b',-.982,.055)
  ball(t*.454,2.799,.13,.152,hair,-1.117,.099)
  ball(t*.454-.042,2.851,.04,.04,white,-1.21)
  ball(t*.454+.05,2.751,.022,.022,cream,-1.209)
  ball(t*.489,3.073,.125,.028,hair,-1.103,.03,t*.11)
  ball(t*1.023,3.24,.124,.344,hair,-.739,.176,t*.144)
 if n==0:
  for i in range(4):ball(-.64+i*.392,3.662+.045*i,.322,.52,hair,-.831,.236,.74)
  ball(.83,3.6,.219,.456,hair,-.712,.218,-.45)
  for t in [-1,1]:ball(.17*t,4.27,.083,.231,mint,0,.07,.95*t)
 elif n==1:
  for t in [-1,1]:ball(t*.547,3.673,.629,.343,hair,-.832,.229,t*.424)
 else:
  for i in range(-3,4):ball(i*.261,3.622-.021*i*i,.236,.383,hair,-.845,.224,.065*i)
  for i in range(2):ball(.823,3.425+.138*i,.162,.043,[red,gold][i],-1.11,.052,.3)
 ball(0,2.637,.059,.038,'f39873',-1.161)
 smile(0,2.52,-1.153,.142)
for i in range(3):kid(i);render('kid'+str(i))
if '--avatars-only' in __import__('sys').argv: raise SystemExit(0)
for name,c in [('pajamas',blue),('cape',purple),('spacesuit',white),('raincoat',gold)]:
 ball(0,1.46,.765,.79,c,0,.56)
 for t in (-1,1):
  ball(t*.745,1.62,.239,.396,c,-.07,.3,-.42*t)
  ball(t*.26,1.89,.31,.175,cream,-.46,.09,t*.42)
 if name=='spacesuit':
  ball(0,1.4,.37,.233,blue,-.55,.1)
  for t in (-1,0,1):ball(.17*t,1.42,.052,.05,[red,gold,mint][t],-.65)
 else:
  for x,z,w in [(0,1.39,.195),(-.42,1.18,.1),(.39,1.64,.083)]:star(x,z,-.57,w)
 render(name)
for name,c in [('bunny',cream),('tiger','fa8c22'),('dino',mint),('crown',gold),('pilot',blue)]:
 if name=='crown':
  for i in range(-2,3):ball(i*.31,4.08,.2,.37+(.25 if i==0 else .1),gold,0,.18,i*.25)
  ball(0,3.88,.97,.21,gold)
  star(0,4.16,-.89,.24,red)
 else:
  ball(0,3.79,1.27,.56,c,0,.94)
  ball(0,3.49,1.28,.158,cream,-.57,.31)
  for t in [-1,1]:
   if name=='bunny':
    ball(t*.48,4.45,.228,.545,c,0,.18,t*.32)
    ball(t*.48,4.48,.123,.362,pink,-.145,.05,t*.32)
   elif name=='tiger':
    ball(t*.82,4.18,.29,.29,ink)
    ball(t*.82,4.18,.205,.205,pink,-.18)
   elif name=='dino':eye(t*.395,3.97,-.86,.105)
   elif name=='pilot':
    ball(.46*t,3.85,.355,.33,ink,-.96)
    ball(.46*t,3.85,.283,.24,'5dc0e7',-1.16)
  if name=='dino':
   for t in [-1,0,1]:ball(t*.4,4.27,.16,.26,gold,0,.18,t*.32)
  elif name!='pilot':star(0,3.85,-.955,.21)
 render(name)
for i,c in enumerate([pink,blue,purple,gold]):
 for t in [-1,1]:
  ball(.34*t,.38,.344,.265,c,-.12,.45)
  star(.34*t,.39,-.58,.125,cream)
 render(['slippers','boots','skates','shoes'][i])
for name,c in [('turtle',mint),('bear','bc6632'),('bird',gold),('bunnyPal',cream)]:
 x=1.54
 ball(x,.54,.49,.44,c)
 for t in [-1,1]:
  ball(x+.29*t,.28,.21,.16,c,-.29)
  if name in ('bear','bunnyPal'):ball(x+.35*t,1.39,.16,.395 if name=='bunnyPal' else .16,c)
 ball(x,1,.546,.49,c,-.08)
 if name=='turtle':ball(x,.68,.55,.36,'116d64',.25)
 for t in [-1,1]:eye(x+t*.188,1.046,-.55,.055)
 smile(x,.914,-.57,.085)
 star(x,.46,-.465,.13)
 render(name)
