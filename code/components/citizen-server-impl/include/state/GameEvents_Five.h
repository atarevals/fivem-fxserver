#pragma once

// Game events that clients send as a bit stream. Each has two parsers with the same result: the original one, and one
// in Rust (components/citizen-server-state/rust) that is used if the build provides the library.
// tests/server/TestOneSyncRust.cpp compares them.

#include <cstddef>
#include <type_traits>

#include <msgpack.hpp>

#include <state/RlMessageBuffer.h>

namespace OneSyncParseFlags
{
// mirrored by ParseFlags in lib.rs
enum : uint32_t
{
	LengthHack = 1 << 0,
	Build2060 = 1 << 1,
	Build2944 = 1 << 2,
};
}

struct CFireEvent
{
	void Parse(rl::MessageBufferView& buffer);

	void ParseCpp(rl::MessageBufferView& buffer, uint32_t flags);
#ifdef ONESYNC_RUST
	void ParseRust(rl::MessageBufferView& buffer, uint32_t flags);
#endif

	inline std::string GetName()
	{
		return "fireEvent";
	}

	struct fire
	{
		int v1;
		bool isEntity;
		bool v2;
		uint16_t entityGlobalId;
		uint16_t v3;
		bool v4;
		float v5X;
		float v5Y;
		float v5Z;
		float posX;
		float posY;
		float posZ;
		uint16_t v7;
		bool v8;
		uint8_t maxChildren;
		float v10;
		float v11;
		bool v12;
		int weaponHash;
		int v13;
		uint16_t fireId;

		MSGPACK_DEFINE_MAP(v1,isEntity,v2,entityGlobalId,v3,v4,v5X,v5Y,v5Z,posX,posY,posZ,v7,v8,maxChildren,v10,v11,v12,weaponHash, v13,fireId);
	};

	std::vector<fire> fires;

	MSGPACK_DEFINE(fires);
};

inline void CFireEvent::ParseCpp(rl::MessageBufferView& buffer, uint32_t flags)
{
	int count = buffer.Read<int>(3);
	if (count > 5)
		count = 5;

	for (int i = 0; i < count; i++)
	{
		fire f{};
		f.v1 = buffer.Read<int>(4);
		f.isEntity = buffer.Read<uint8_t>(1);
		f.v2 = f.isEntity;
		if (f.isEntity)
		{
			f.entityGlobalId = buffer.Read<uint16_t>(13);
			f.v3 = f.entityGlobalId;
		}
		else
		{
			f.entityGlobalId = 0;
			f.v3 = 0;
		}
		if (buffer.Read<uint8_t>(1))
		{
			f.v5X = buffer.ReadSignedFloat(19, 27648.0f);
			f.v5Y = buffer.ReadSignedFloat(19, 27648.0f);
			f.v5Z = buffer.ReadFloat(19, 4416.0f) - 1700.0f;
		}
		else
		{
			f.v5X = 0.0f;
			f.v5Y = 0.0f;
			f.v5Z = 0.0f;
		}
		f.posX = buffer.ReadSignedFloat(19, 27648.0f);
		f.posY = buffer.ReadSignedFloat(19, 27648.0f);
		f.posZ = buffer.ReadFloat(19, 4416.0f) - 1700.0f;
		f.v7 = buffer.Read<uint16_t>(13);
		f.v8 = buffer.Read<uint8_t>(1);
		f.maxChildren = buffer.Read<uint8_t>(5);
		f.v10 = (buffer.Read<int>(16) / 65535.0f) * 90.0f;
		f.v11 = (buffer.Read<int>(16) / 65535.0f) * 25.0f;
		if (buffer.Read<uint8_t>(1)) {
			f.weaponHash = buffer.Read<int>(32);
			f.v13 = f.weaponHash;
		}
		else
		{
			f.weaponHash = 0;
			f.v13 = 0;
		}
		f.fireId = buffer.Read<uint16_t>(16);
		fires.push_back(f);
	}
}

struct CExplosionEvent
{
	void Parse(rl::MessageBufferView& buffer);

	void ParseCpp(rl::MessageBufferView& buffer, uint32_t flags);
#ifdef ONESYNC_RUST
	void ParseRust(rl::MessageBufferView& buffer, uint32_t flags);
#endif

	inline std::string GetName()
	{
		return "explosionEvent";
	}

	uint16_t f186;
	uint16_t f208;
	int ownerNetId;
	uint16_t f214;
	int explosionType;
	float damageScale;

	float posX;
	float posY;
	float posZ;

	bool f242;
	uint16_t f104;
	float cameraShake;

	bool isAudible;
	bool f189;
	bool isInvisible;
	bool f126;
	bool f241;
	bool f243;

	uint16_t f210;

	float unkX;
	float unkY;
	float unkZ;

	bool f190;
	bool f191;

	uint32_t f164;
	
	float posX224;
	float posY224;
	float posZ224;

	bool f240;
	uint16_t f218;
	bool f216;

	MSGPACK_DEFINE_MAP(f186,f208,ownerNetId,f214,explosionType,damageScale,posX,posY,posZ,f242,f104,cameraShake,isAudible,f189,isInvisible,f126,f241,f243,f210,unkX,unkY,unkZ,f190,f191,f164,posX224,posY224,posZ224,f240,f218,f216);
};

inline void CExplosionEvent::ParseCpp(rl::MessageBufferView& buffer, uint32_t flags)
{
	f186 = buffer.Read<uint16_t>(16);
	f208 = buffer.Read<uint16_t>(13);
	ownerNetId = buffer.Read<uint16_t>(13);
	f214 = buffer.Read<uint16_t>(13); // 1604+
	explosionType = buffer.ReadSigned<int>(8); // 1604+ bit size
	damageScale = buffer.Read<int>(8) / 255.0f;

	posX = buffer.ReadSignedFloat(22, 27648.0f);
	posY = buffer.ReadSignedFloat(22, 27648.0f);
	posZ = buffer.ReadFloat(22, 4416.0f) - 1700.0f;

	f242 = buffer.Read<uint8_t>(1);
	f104 = buffer.Read<uint16_t>(16);
	cameraShake = buffer.Read<int>(8) / 127.0f;

	isAudible = buffer.Read<uint8_t>(1);
	f189 = buffer.Read<uint8_t>(1);
	isInvisible = buffer.Read<uint8_t>(1);
	f126 = buffer.Read<uint8_t>(1);

	if (flags & OneSyncParseFlags::Build2944)
	{
		auto unk2944 = buffer.Read<uint8_t>(1);
	}

	f241 = buffer.Read<uint8_t>(1);
	f243 = buffer.Read<uint8_t>(1); // 1604+

	f210 = buffer.Read<uint16_t>(13);

	unkX = buffer.ReadSignedFloat(16, 1.1f);
	unkY = buffer.ReadSignedFloat(16, 1.1f);
	unkZ = buffer.ReadSignedFloat(16, 1.1f);

	f190 = buffer.Read<uint8_t>(1);
	f191 = buffer.Read<uint8_t>(1);

	f164 = buffer.Read<uint32_t>(32);
	
	if (f242)
	{
		posX224 = buffer.ReadSignedFloat(31, 27648.0f);
		posY224 = buffer.ReadSignedFloat(31, 27648.0f);
		posZ224 = buffer.ReadFloat(31, 4416.0f) - 1700.0f;
	}
	else
	{
		posX224 = 0;
		posY224 = 0;
		posZ224 = 0;
	}

	if (flags & OneSyncParseFlags::Build2060) // >= 1868: f_168
	{
		auto f168 = buffer.Read<uint32_t>(32);
	}

	f240 = buffer.Read<uint8_t>(1);
	if (f240)
	{
		f218 = buffer.Read<uint16_t>(16);

		if (f191)
		{
			f216 = buffer.Read<uint8_t>(8);
		}
	}
}

#ifdef ONESYNC_RUST
// The structs are filled in by Rust, events.rs has the same assertions.
static_assert(std::is_standard_layout_v<CFireEvent::fire> && sizeof(CFireEvent::fire) == 64 && offsetof(CFireEvent::fire, posX) == 24 && offsetof(CFireEvent::fire, fireId) == 60);
static_assert(std::is_standard_layout_v<CExplosionEvent> && sizeof(CExplosionEvent) == 88 && offsetof(CExplosionEvent, f210) == 46 && offsetof(CExplosionEvent, f216) == 84);

extern "C"
{
	size_t onesync_parse_fire_event(const uint8_t* data, size_t size, uint32_t flags, CFireEvent::fire* out);
	void onesync_parse_explosion_event(const uint8_t* data, size_t size, uint32_t flags, CExplosionEvent* out);
}

inline void CFireEvent::ParseRust(rl::MessageBufferView& buffer, uint32_t flags)
{
	fires.resize(5);
	fires.resize(onesync_parse_fire_event(buffer.GetBuffer().data(), buffer.GetBuffer().size(), flags, fires.data()));
}

inline void CExplosionEvent::ParseRust(rl::MessageBufferView& buffer, uint32_t flags)
{
	onesync_parse_explosion_event(buffer.GetBuffer().data(), buffer.GetBuffer().size(), flags, this);
}
#endif
